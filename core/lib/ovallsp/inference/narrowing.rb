# frozen_string_literal: true

module Ovallsp
  module Inference
    # What a condition proves about the variables in it, once it is known
    # to have held or to have failed.
    module Narrowing
      CLASS_TESTS = %i[is_a? kind_of? instance_of?].freeze
      ABSENCE_TESTS = { nil?: true, blank?: true, present?: false }.freeze

      VARIABLES = [
        Prism::LocalVariableReadNode, Prism::InstanceVariableReadNode, Prism::ClassVariableReadNode,
        Prism::GlobalVariableReadNode, Prism::LocalVariableWriteNode, Prism::InstanceVariableWriteNode,
        Prism::ClassVariableWriteNode, Prism::GlobalVariableWriteNode
      ].freeze

      private

      def truthy_part(type)
        case type
        when Types::NIL then Types::NEVER
        when Types::Union then Types.join(type.members.reject { |member| member == Types::NIL })
        else type
        end
      end

      # What is left of a value that turned out nil or false.
      def falsy_part(type)
        case type
        when Types::Union then Types.join(type.members.map { |member| falsy_part(member) })
        when Types::Unknown, Types::NIL then type
        when Types::Nominal then type.name == "Boolean" ? type : Types::NEVER
        else Types::NEVER
        end
      end

      def always_truthy?(type)
        !Types.uncertain?(type) && falsy_part(type).is_a?(Types::Never)
      end

      def present_part(type)
        type.is_a?(Types::Union) ? Types.remove_nil(type) : type
      end

      def maybe_nil?(type)
        type.is_a?(Types::Union) ? type.members.any? { |member| maybe_nil?(member) } : type == Types::NIL || Types.uncertain?(type)
      end

      def narrowed(env, predicate, held)
        copy = env.dup
        narrow!(copy, predicate, held)
        copy
      end

      def narrow!(env, node, held)
        case node
        when Prism::ParenthesesNode
          last = node.body.is_a?(Prism::StatementsNode) ? node.body.body.last : nil
          narrow!(env, last, held) if last
        when Prism::AndNode then narrow_both!(env, node, held, conjunction: true)
        when Prism::OrNode then narrow_both!(env, node, held, conjunction: false)
        when *VARIABLES
          refine!(env, node) { |type| held ? truthy_part(type) : falsy_part(type) }
        when Prism::CallNode then narrow_by_call!(env, node, held)
        end
      end

      # `a && b` held means both did; failed, it proves something only when
      # both halves prove the same thing.
      def narrow_both!(env, node, held, conjunction:)
        if held == conjunction
          narrow!(env, node.left, held)
          narrow!(env, node.right, held)
        else
          first = narrowed(env, node.left, held)
          second = narrowed(env, node.right, held)
          env.keys.each { |name| env[name] = Types.join([first[name], second[name]]) }
        end
      end

      def narrow_by_call!(env, node, held)
        return narrow!(env, node.receiver, !held) if node.name == :! && node.receiver

        argument = node.arguments&.arguments&.first
        if node.name == :=== && argument && constant?(node.receiver)
          return refine!(env, argument) { |type| of_class(type, class_named(node.receiver), held) }
        end

        if variable?(tested(node.receiver))
          narrow_receiver!(env, node, argument, held)
        elsif node.safe_navigation? && held
          narrow!(env, node.receiver, true)
        end
      end

      # `(row = fetch).nil?` tests `row`.
      def tested(node)
        while node.is_a?(Prism::ParenthesesNode) && node.body.is_a?(Prism::StatementsNode) && node.body.body.length == 1
          node = node.body.body.first
        end
        node
      end

      def narrow_receiver!(env, node, argument, held)
        receiver = tested(node.receiver)
        if ABSENCE_TESTS.key?(node.name)
          absent = ABSENCE_TESTS[node.name] == held
          # `blank?` is true of an empty string too, so only `nil?` proves
          # nil when it holds.
          return if absent && node.name != :nil?

          refine!(env, receiver) { |type| absent ? nil_part(type) : truthy_or_false_part(type) }
        elsif CLASS_TESTS.include?(node.name) && constant?(argument)
          refine!(env, receiver) { |type| of_class(type, class_named(argument), held) }
        elsif node.name == :== && argument
          narrow_by_equality!(env, receiver, argument, held)
        elsif node.name == :respond_to? && held
          # The object has more than its class promises.
          refine!(env, receiver) { |type| Types.normalize_union([truthy_or_false_part(type), Types::UNKNOWN]) }
        elsif node.safe_navigation? && held
          refine!(env, receiver) { |type| truthy_part(type) }
        end
      end

      def narrow_by_equality!(env, variable, argument, held)
        if argument.is_a?(Prism::NilNode)
          refine!(env, variable) { |type| held ? nil_part(type) : truthy_or_false_part(type) }
        elsif held && Types::LiteralTypes.for_node(argument)
          refine!(env, variable) { |type| truthy_or_false_part(type) }
        end
      end

      def nil_part(type)
        return type if type.is_a?(Types::Unknown)

        Types::NIL
      end

      # Everything but nil.
      def truthy_or_false_part(type) = truthy_part(type)

      # Replaces a variable's type, unless the test contradicts what is
      # known: code that asks whether a String is nil has a reason this
      # evaluation did not see, so the variable is then unknown.
      def refine!(env, node)
        name = node.name if variable?(node)
        return unless name

        current = env.fetch(name) do
          if name.start_with?("$") then read_global(name, env)
          elsif member?(name) then declared_member(name)
          end
        end
        return if current.nil?

        refined = yield(current)
        env[name] = refined.is_a?(Types::Never) ? Types::UNKNOWN : refined
      end

      def variable?(node)
        VARIABLES.include?(node.class)
      end

      def constant?(node) = node.is_a?(Prism::ConstantReadNode) || node.is_a?(Prism::ConstantPathNode)

      def class_named(node)
        written = constant_name(node)
        written && @classes.resolve(written, nesting: @frame.nesting, lexical_only: @frame.singleton_body)
      end

      # The part of `type` that is, or is not, an instance of `klass`.
      def of_class(type, klass, held)
        return type unless klass

        members = type.is_a?(Types::Union) ? type.members : [type]
        held ? instances_of(members, klass) : Types.join(members.reject { |member| instance?(member, klass) == true })
      end

      def instances_of(members, klass)
        kept = members.filter_map do |member|
          case instance?(member, klass)
          when true then member
          when nil then klass
          else klass if more_general?(member, klass)
          end
        end
        kept.empty? ? instance_type(klass) : Types.normalize_union(kept.map { |type| type.equal?(klass) ? instance_type(klass) : type })
      end

      def instance_type(klass)
        case klass.name
        when "NilClass" then Types::NIL
        when "TrueClass", "FalseClass" then BOOLEAN_TYPE
        when "Array" then Types.array_of(Types::UNKNOWN)
        when "Hash" then Types.hash_of(Types::UNKNOWN, Types::UNKNOWN)
        else klass
        end
      end

      BOOLEAN_TYPE = Types::Nominal.new(name: "Boolean")

      def instance?(type, klass)
        return nil if type.is_a?(Types::Unknown)
        return klass.name == "NilClass" if type == Types::NIL
        return %w[Class Module Object].include?(klass.name) if Types.class_object?(type)

        name = type.is_a?(Types::ProcType) ? "Proc" : Types.base_nominal(type)&.name
        name && @classes.descends?(name, klass.name)
      end

      def more_general?(type, klass)
        name = Types.base_nominal(type)&.name
        !name.nil? && @classes.descends?(klass.name, name) != false
      end

      # One `when` clause: `subject` is what `case` was given.
      def narrowed_by_when(env, predicate, subject, clause, held)
        copy = env.dup
        if predicate.nil?
          clause.conditions.each { |condition| narrow!(copy, condition, held) } if clause.conditions.length == 1 || !held
          return copy
        end
        return copy unless variable?(predicate)

        tested = clause.conditions.map { |condition| tested_class(condition) }
        if held
          return copy if tested.any?(&:nil?) || subject.nil?

          refine!(copy, predicate) { |type| Types.join(tested.map { |klass| of_class(type, klass, true) }) }
        else
          excluded = clause.conditions.zip(tested).filter_map { |condition, klass| klass if constant?(condition) || condition.is_a?(Prism::NilNode) }
          refine!(copy, predicate) { |type| excluded.reduce(type) { |rest, klass| of_class(rest, klass, false) } }
        end
        copy
      end

      # The class whose instances alone can match `when condition`.
      def tested_class(condition)
        return class_named(condition) if constant?(condition)
        return Types.core("NilClass") if condition.is_a?(Prism::NilNode)
        return nil if condition.is_a?(Prism::RegularExpressionNode) || condition.is_a?(Prism::RangeNode)

        literal = Types::LiteralTypes.for_node(condition)
        literal if literal.is_a?(Types::Nominal) && literal.name != "Proc" && literal.name != "Integer" && literal.name != "Float"
      end
    end
  end
end
