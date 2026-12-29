# frozen_string_literal: true

module Ovallsp
  module Inference
    # Pattern matching: which variables a pattern binds, and to what.
    module Patterns
      private

      def eval_case_match(node, env)
        subject = eval_node(node.predicate, env)
        branches = node.conditions.each_with_index.map do |clause, index|
          taken = env.dup
          matched = bind_pattern(clause.pattern, subject, taken)
          if variable?(node.predicate) && matched && !matched.is_a?(Types::Unknown)
            refine!(taken, node.predicate) { matched }
          end
          clause_branch(clause, node.conditions[index + 1] || node.else_clause, node.end_keyword_loc, taken)
        end
        # With no `else`, a value nothing matched raises.
        branches << else_branch(node.else_clause, env.dup) if node.else_clause
        join_branches(env, branches)
      end

      def eval_match_required(node, env)
        bind_pattern(node.pattern, eval_node(node.value, env), env)
        Types::NIL
      end

      def eval_match_write(node, env)
        type = eval_node(node.call, env)
        captured = Types.normalize_union([Types.core("String"), Types::NIL])
        node.targets.each { |target| assign_target(target, captured, env) }
        type
      end

      # Binds what `pattern` binds and answers the type of a value that
      # matched it.
      def bind_pattern(pattern, type, env)
        case pattern
        when nil then type
        when Prism::LocalVariableTargetNode
          assign_target(pattern, type, env)
          type
        when Prism::ImplicitNode then bind_pattern(pattern.value, type, env)
        when Prism::CapturePatternNode
          matched = bind_pattern(pattern.value, type, env)
          assign_target(pattern.target, matched, env)
          matched
        when Prism::AlternationPatternNode
          Types.join([bind_pattern(pattern.left, type, env), bind_pattern(pattern.right, type, env)])
        when Prism::ParenthesesNode then bind_pattern(pattern.body.is_a?(Prism::StatementsNode) ? pattern.body.body.last : pattern.body, type, env)
        when Prism::IfNode, Prism::UnlessNode
          matched = bind_pattern(pattern.statements.body.last, type, env)
          eval_node(pattern.predicate, env)
          narrow!(env, pattern.predicate, pattern.is_a?(Prism::IfNode))
          matched
        when Prism::ConstantReadNode, Prism::ConstantPathNode
          eval_node(pattern, env)
          of_class(type, class_named(pattern), true)
        when Prism::ArrayPatternNode, Prism::FindPatternNode then bind_array_pattern(pattern, type, env)
        when Prism::HashPatternNode then bind_hash_pattern(pattern, type, env)
        when Prism::NilNode then Types::NIL
        else
          literal = eval_node(pattern, env)
          exact_literal?(pattern) ? literal : type
        end
      end

      def exact_literal?(pattern)
        [Prism::StringNode, Prism::SymbolNode, Prism::TrueNode, Prism::FalseNode].include?(pattern.class)
      end

      def pattern_subject(pattern, type, env)
        return type unless pattern.constant

        eval_node(pattern.constant, env)
        of_class(type, class_named(pattern.constant), true)
      end

      def bind_array_pattern(pattern, type, env)
        subject = pattern_subject(pattern, type, env)
        list = part_named(subject, "Array")
        find = pattern.is_a?(Prism::FindPatternNode)
        before = find ? [] : pattern.requireds
        after = find ? pattern.requireds : pattern.posts
        before.each_with_index { |inner, index| bind_pattern(inner, item_at(list, index), env) }
        after.each { |inner| bind_pattern(inner, item_at(list, nil), env) }
        rests = find ? [pattern.left, pattern.right] : [pattern.rest]
        rests.each do |rest|
          next unless rest.is_a?(Prism::SplatNode) && rest.expression

          assign_target(rest.expression, Types.array_of(item_at(list, nil)), env)
        end
        pattern.constant ? subject : list || Types.array_of(Types::UNKNOWN)
      end

      def bind_hash_pattern(pattern, type, env)
        subject = pattern_subject(pattern, type, env)
        record = part_named(subject, "Hash")
        pattern.elements.each do |element|
          next unless element.is_a?(Prism::AssocNode)

          key = element.key.is_a?(Prism::SymbolNode) ? element.key.unescaped.to_sym : nil
          bind_pattern(element.value, field_of(subject, record, key), env)
        end
        if pattern.rest.is_a?(Prism::AssocSplatNode) && pattern.rest.value
          assign_target(pattern.rest.value, record ? record.with(elements: nil) : Types.hash_of(Types.core("Symbol"), Types::UNKNOWN), env)
        end
        pattern.constant ? subject : record || Types.hash_of(Types::UNKNOWN, Types::UNKNOWN)
      end

      def part_named(type, name)
        members = type.is_a?(Types::Union) ? type.members : [type]
        members.find { |member| member.is_a?(Types::Generic) && member.name == name }
      end

      def item_at(list, index)
        return Types::UNKNOWN unless list

        (index && list.elements.is_a?(Array) && list.elements[index]) || list.type_arg
      end

      # An object matched by keys is asked for each of them.
      def field_of(subject, record, key)
        return (key && record.elements.is_a?(Hash) && record.elements[key]) || record.type_arg if record
        return Types::UNKNOWN if key.nil? || subject.is_a?(Types::Unknown)

        @calls.resolve(subject, Call.simple(key))
      end
    end
  end
end
