# frozen_string_literal: true

require "prism"
require_relative "../types"
require_relative "../types/literal_types"
require_relative "call"
require_relative "call_resolver"
require_relative "classes"
require_relative "frame"
require_relative "narrowing"
require_relative "patterns"

module Ovallsp
  module Inference
    # Evaluates Ruby source to types, in program order, in one pass.
    #
    # `env` maps a variable's name to its type and is updated in place as
    # statements run; a branch works on a copy and the copies are joined
    # where the branches meet. Every node's type is reported to `recorder`,
    # which is how a whole file's worth of answers comes out of one walk.
    class Evaluator
      include Narrowing
      include Patterns

      MAX_LOOP_PASSES = 2
      MAX_NESTED_REPEATS = 3
      MAX_TUPLE = 16
      STANDARD_ERROR = Types.core("StandardError")
      BOOLEAN = Types::Nominal.new(name: "Boolean")
      # Methods that never come back, when called on nothing.
      DIVERGING = %i[raise fail exit exit! abort throw].freeze
      SELF_IS_AN_INSTANCE = %i[define_method].freeze
      SELF_IS_THE_RECEIVER = %i[instance_eval instance_exec class_eval class_exec module_eval module_exec].freeze

      # A parameter whose default is nil.
      NOTHING_KNOWN = Types.normalize_union([Types::NIL, Types::UNKNOWN])

      class NullRecorder
        def type(_node, _type) = nil
        def scope(_from, _to, _env, _frame) = nil
        def call(_node, _receiver, _call) = nil
        def method_definition(_node, _frame) = nil
      end

      attr_reader :frame, :classes, :calls

      def initialize(services:, trail:, frame:, recorder: NullRecorder.new, classes: Classes.new(services))
        @services = services
        @trail = trail
        @frame = frame
        @recorder = recorder
        @classes = classes
        @calls = CallResolver.new(services: services, trail: trail, classes: classes)
        @containers = ContainerMethods.new(@calls)
        @breaks = {}.compare_by_identity
        @repeats = 0
        @extent = nil
      end

      # The value of a method body: what it falls off the end with, or
      # returns on the way. A method that only ever raises answers UNKNOWN,
      # because that is how Ruby spells an abstract one.
      def eval_method(node, parameter_types: {})
        env = {}
        @uses = @services.guesses&.uses_in(node)
        bind_parameters(node.parameters, env, parameter_types)
        value = scoped(node.location.start_offset, node.location.end_offset, env) { eval_body(node.body, env) }
        type = Types.join([value, *@frame.returns])
        type.is_a?(Types::Never) ? Types::UNKNOWN : type
      end

      def eval_node(node, env)
        return Types::NIL if node.nil?

        @trail.budget.step!
        type = evaluate(node, env)
        @recorder.type(node, type)
        type
      end

      def in_frame(frame)
        previous = @frame
        @frame = frame
        yield
      ensure
        @frame = previous
      end

      private

      def eval_body(body, env) = body ? eval_node(body, env) : Types::NIL

      # Evaluates what lies between two offsets. A statement list ends with
      # its last statement, but a cursor on the blank line after it is
      # still inside the method, branch or block that holds it.
      def scoped(from, to, env)
        outer = @extent
        @extent = to
        @recorder.scope(from, to, env, @frame)
        yield
      ensure
        @extent = outer
      end

      # Where the clause starting at `node` gives way to the next one.
      def until_next(node, *followers)
        followers.compact.map(&:start_offset).min || node.location.end_offset
      end

      def evaluate(node, env)
        case node.type
        when :statements_node then eval_statements(node, env)
        when :program_node then eval_node(node.statements, env)
        when :parentheses_node, :embedded_statements_node
          inner = node.type == :parentheses_node ? node.body : node.statements
          eval_node(inner, env)

        when :call_node then eval_call(node, env)
        when :local_variable_read_node then env.fetch(node.name, Types::UNKNOWN)
        when :it_local_variable_read_node then env.fetch(:it, Types::UNKNOWN)
        when :instance_variable_read_node, :class_variable_read_node then read_member(node.name, env)
        when :global_variable_read_node then read_global(node.name, env)
        when :local_variable_write_node, :instance_variable_write_node, :class_variable_write_node,
             :global_variable_write_node
          assign(node.name, eval_node(node.value, env), env)
        when :local_variable_or_write_node, :instance_variable_or_write_node, :class_variable_or_write_node,
             :global_variable_or_write_node
          eval_or_write(node, env)
        when :local_variable_and_write_node, :instance_variable_and_write_node, :class_variable_and_write_node,
             :global_variable_and_write_node
          eval_and_write(node, env)
        when :local_variable_operator_write_node, :instance_variable_operator_write_node,
             :class_variable_operator_write_node, :global_variable_operator_write_node
          assign(node.name, operate(read_variable(node.name, env), node, env), env)
        when :multi_write_node then eval_multi_write(node, env)

        when :constant_read_node, :constant_path_node then eval_constant(node, env)
        when :constant_write_node, :constant_path_write_node then eval_constant_write(node, env)
        when :constant_or_write_node, :constant_and_write_node, :constant_operator_write_node,
             :constant_path_or_write_node, :constant_path_and_write_node, :constant_path_operator_write_node
          eval_node(node.value, env)

        when :nil_node then Types::NIL
        when :true_node, :false_node, :defined_node, :match_predicate_node, :flip_flop_node
          eval_boolean(node, env)
        when :self_node then @frame.self_type || Types::UNKNOWN
        when :integer_node, :float_node, :rational_node, :string_node, :symbol_node, :regular_expression_node,
             :x_string_node, :source_file_node, :source_line_node, :source_encoding_node, :imaginary_node
          Types::LiteralTypes.for_node(node) || Types::UNKNOWN
        when :interpolated_string_node, :interpolated_symbol_node, :interpolated_x_string_node,
             :interpolated_regular_expression_node, :interpolated_match_last_line_node, :match_last_line_node
          eval_children(node, env)
          Types::LiteralTypes.for_node(node) || Types::UNKNOWN
        when :numbered_reference_read_node, :back_reference_read_node
          Types.normalize_union([Types.core("String"), Types::NIL])
        when :array_node then eval_array(node, env)
        when :hash_node, :keyword_hash_node then eval_hash(node, env)
        when :range_node then eval_range(node, env)
        when :lambda_node then eval_lambda(node, env)
        when :implicit_node then eval_node(node.value, env)

        when :and_node then eval_and(node, env)
        when :or_node then eval_or(node, env)
        when :if_node, :unless_node then eval_conditional(node, env)
        when :case_node then eval_case(node, env)
        when :case_match_node then eval_case_match(node, env)
        when :match_required_node then eval_match_required(node, env)
        when :match_write_node then eval_match_write(node, env)
        when :while_node, :until_node then eval_while(node, env)
        when :for_node then eval_for(node, env)
        when :begin_node then eval_begin(node, env)
        when :rescue_modifier_node then eval_rescue_modifier(node, env)

        when :return_node then eval_return(node, env)
        when :break_node then eval_break(node, env)
        when :next_node then eval_next(node, env)
        when :redo_node, :retry_node then Types::NEVER
        when :yield_node then eval_yield(node, env)
        when :super_node, :forwarding_super_node then eval_super(node, env)

        when :call_or_write_node, :call_and_write_node, :call_operator_write_node then eval_call_write(node, env)
        when :index_or_write_node, :index_and_write_node, :index_operator_write_node then eval_index_write(node, env)

        when :def_node then eval_def(node, env)
        when :class_node, :module_node then eval_namespace(node, env)
        when :singleton_class_node then eval_singleton_class(node, env)
        when :splat_node, :assoc_splat_node
          node.respond_to?(:expression) ? eval_node(node.expression, env) : eval_node(node.value, env)
          Types::UNKNOWN
        when :alias_method_node, :undef_node then Types::NIL
        when :shareable_constant_node then eval_node(node.write, env)
        else
          eval_children(node, env)
          Types::UNKNOWN
        end
      end

      def eval_children(node, env)
        node.compact_child_nodes.each { |child| eval_node(child, env) }
      end

      # --- statements and variables ------------------------------------

      def eval_statements(node, env)
        result = Types::NIL
        ended = false
        extent = @extent || Float::INFINITY
        node.body.each do |statement|
          @recorder.scope(statement.location.start_offset, extent, env, @frame)
          type = eval_node(statement, env)
          @recorder.scope(statement.location.end_offset, extent, env, @frame)
          # What follows a `return` is still read, so that hovering it
          # answers, but it cannot be what the statements evaluate to.
          result = type unless ended
          ended ||= type.is_a?(Types::Never)
        end
        result
      end

      def assign(name, type, env)
        @frame.record_write(name, type) if member?(name)
        return type if type.is_a?(Types::Never)

        env[name] = guessed(name, type)
      end

      # What nothing says the type of, where guessing is allowed.
      def guessed(name, type)
        return type unless @uses && (type.is_a?(Types::Unknown) || type == NOTHING_KNOWN)

        @services.guesses.type_of(name, @uses, @frame.nesting) || type
      end

      def member?(name) = name.start_with?("@")

      def read_variable(name, env)
        return env.fetch(name, Types::UNKNOWN) unless member?(name)

        read_member(name, env)
      end

      def read_member(name, env)
        env.fetch(name) { guessed(name, declared_member(name) || Types::UNKNOWN) }
      end

      # What the rest of the class assigns this variable; nil when nothing
      # does, or when the only thing that does is being evaluated now.
      def declared_member(name)
        @frame.variables&.type_of(name)
      end

      def read_global(name, env)
        env.fetch(name) { @services.signatures&.global_type(name.to_s) || Types::UNKNOWN }
      end

      def eval_or_write(node, env)
        name = node.name
        existing = env.fetch(name) { member?(name) ? declared_member(name) : initial_value(name) }
        after = env.dup
        written = eval_node(node.value, after)
        merge!(env, [env.dup, after]) unless written.is_a?(Types::Never)
        type = if existing.nil? then written
               elsif env.key?(name) && always_truthy?(existing) then existing
               else Types.join([truthy_part(existing), written])
               end
        assign(name, type, env)
      end

      # A local that has not been assigned is nil; a global might be
      # anything.
      def initial_value(name) = name.start_with?("$") ? Types::UNKNOWN : Types::NIL

      def eval_and_write(node, env)
        existing = read_variable(node.name, env)
        written = eval_node(node.value, env)
        assign(node.name, Types.join([falsy_part(existing), written]), env)
      end

      def operate(existing, node, env)
        value = eval_node(node.value, env)
        @calls.resolve(existing, Call.new(name: node.binary_operator, positionals: [value],
                                          literal_arguments: [literal_value(node.value)]))
      end

      def eval_multi_write(node, env)
        value = eval_node(node.value, env)
        assign_targets(node, value, env)
        value
      end

      # `lefts`, `rest` and `rights`, as both a multiple assignment and a
      # destructured parameter have them.
      def assign_targets(node, value, env)
        lefts = node.lefts
        rights = node.rights
        types = destructure(value, lefts.length + rights.length, rest: !node.rest.nil?)
        lefts.each_with_index { |target, index| assign_target(target, types[index] || Types::NIL, env) }
        middle = types[lefts.length...(types.length - rights.length)] || []
        if node.rest.is_a?(Prism::SplatNode) && node.rest.expression
          assign_target(node.rest.expression, Types.array_of(rest_element(value, middle)), env)
        end
        tail = rights.empty? ? [] : types.last(rights.length)
        rights.each_with_index { |target, index| assign_target(target, tail[index] || Types::NIL, env) }
      end

      def rest_element(value, middle)
        return Types.normalize_union(middle) unless middle.empty?

        value.is_a?(Types::Generic) && value.name == "Array" ? value.type_arg : Types::UNKNOWN
      end

      # The values multiple assignment takes `value` apart into. An array
      # of unknown length has every position filled with its element type.
      def destructure(value, count, rest: false)
        case value
        when Types::Generic
          return [value] unless value.name == "Array"
          return value.elements if value.elements.is_a?(Array) && (rest || value.elements.length >= count)
          return value.elements + Array.new(count - value.elements.length, Types::NIL) if value.elements.is_a?(Array)

          Array.new(count, value.type_arg)
        when Types::Union
          parts = value.members.map { |member| destructure(member, count, rest: false) }
          Array.new(count) { |index| Types.normalize_union(parts.map { |part| part[index] || Types::NIL }) }
        when Types::Unknown then Array.new(count, Types::UNKNOWN)
        else [value]
        end
      end

      def assign_target(target, type, env)
        case target.type
        when :local_variable_target_node, :instance_variable_target_node, :class_variable_target_node,
             :global_variable_target_node, :required_parameter_node
          assign(target.name, type, env)
        when :multi_target_node then assign_targets(target, type, env)
        when :splat_node then assign_target(target.expression, Types.array_of(type), env) if target.expression
        when :call_target_node then eval_node(target.receiver, env)
        when :index_target_node
          eval_node(target.receiver, env)
          target.arguments&.arguments&.each { |argument| eval_node(argument, env) }
        end
        @recorder.type(target, type)
      end

      # --- literals ----------------------------------------------------

      def eval_boolean(node, env)
        case node.type
        when :true_node, :false_node then return BOOLEAN
        when :defined_node then return Types.normalize_union([Types.core("String"), Types::NIL])
        when :match_predicate_node then bind_pattern(node.pattern, eval_node(node.value, env), env)
        else eval_children(node, env)
        end
        BOOLEAN
      end

      def eval_array(node, env)
        return Types.array_of(Types::UNKNOWN, elements: []) if node.elements.empty?

        splat = false
        types = node.elements.flat_map do |element|
          next [eval_node(element, env)] unless element.is_a?(Prism::SplatNode)

          value = element.expression ? eval_node(element.expression, env) : Types::UNKNOWN
          splat ||= !tuple?(value)
          tuple?(value) ? value.elements : [splatted(value)]
        end
        return Types.array_of(Types::UNKNOWN, elements: []) if types.empty?

        elements = types unless splat || types.length > MAX_TUPLE
        Types.array_of(ContainerMethods.held(types), elements: elements)
      end

      def tuple?(type) = type.is_a?(Types::Generic) && type.elements.is_a?(Array)

      def splatted(value)
        return Types::UNKNOWN if Types.uncertain?(value)

        # nil splats to nothing, and each branch to its own elements.
        if value.is_a?(Types::Union)
          members = value.members.reject { |member| member == Types::NIL }
          return Types.join(members.flat_map { |member| tuple?(member) ? member.elements : [splatted(member)] })
        end

        base = Types.base_nominal(value)
        base && %w[Array Hash Range Set Enumerator].include?(base.name) ? @calls.element_type(value) : value
      end

      def eval_hash(node, env)
        return Types.hash_of(Types::UNKNOWN, Types::UNKNOWN, elements: {}) if node.elements.empty?

        keys = []
        values = []
        fields = {}
        node.elements.each do |element|
          if element.is_a?(Prism::AssocNode)
            keys << eval_node(element.key, env)
            values << eval_node(element.value, env)
            literal = literal_value(element.key)
            fields = literal.nil? || fields.nil? ? nil : fields.merge(literal => values.last)
          else
            spread = element.respond_to?(:value) && element.value ? eval_node(element.value, env) : Types::UNKNOWN
            keys << (hash_like?(spread) ? spread.type_args.first : Types::UNKNOWN)
            values << (hash_like?(spread) ? spread.type_args.last : Types::UNKNOWN)
            fields = fields && spread.is_a?(Types::Generic) && spread.elements.is_a?(Hash) ? fields.merge(spread.elements) : nil
          end
        end
        Types.hash_of(Types.normalize_union(keys), ContainerMethods.held(values), elements: fields)
      end

      def hash_like?(type) = type.is_a?(Types::Generic) && type.name == "Hash" && type.type_args.length == 2

      def eval_range(node, env)
        bounds = [node.left, node.right].compact.map { |bound| eval_node(bound, env) }
        element = Types.normalize_union(bounds.reject { |bound| bound == Types::NIL })
        return Types.core("Range") if element.is_a?(Types::Unknown)

        Types::Generic.new(name: "Range", type_arg: element, rooted: true)
      end

      def eval_lambda(node, env)
        nested = env.dup
        frame = @frame.isolated
        type = in_frame(frame) do
          with_loop { |exits| Types.join([eval_block_body(node, [], nested), *exits.nexts, *frame.returns]) }
        end
        merge_closure!(env, nested)
        proc_type(parameter_nodes(node).map { |parameter| nested[parameter.name] }, type)
      end

      def proc_type(parameters, answer)
        return Types.core("Proc") if answer.is_a?(Types::Unknown) || answer.is_a?(Types::Never)

        Types::ProcType.new(parameters: parameters.map { |type| type || Types::UNKNOWN }, return_type: answer)
      end

      # The Ruby value of a literal that can serve as a key or an index.
      def literal_value(node)
        case node
        when Prism::SymbolNode then node.unescaped&.to_sym
        when Prism::StringNode then node.unescaped
        when Prism::IntegerNode then node.value
        when Prism::ImplicitNode then nil
        end
      end

      # --- constants, classes and methods ------------------------------

      def eval_constant(node, env)
        written = constant_name(node)
        unless written
          eval_node(node.parent, env) if node.respond_to?(:parent) && node.parent
          return Types::UNKNOWN
        end

        eval_node(node.parent, env) if node.is_a?(Prism::ConstantPathNode) && node.parent
        constant_value(written) || declared_constant(written)
      end

      # What Prism raises for a path that is not constants all the way, by
      # whichever names its version has for them.
      NAMELESS = Prism::ConstantPathNode.constants.grep(/InConstantPathError\z/)
                                        .map { |name| Prism::ConstantPathNode.const_get(name) }.freeze

      def constant_name(node)
        node.full_name
      rescue *NAMELESS
        nil
      end

      # A constant holding a value is what was assigned to it.
      def constant_value(written)
        index = @services.workspace_index
        analyzer = @services.method_analyzer
        return nil unless index && analyzer

        symbol_id = constant_symbol(index, written)
        return nil unless symbol_id

        summary = analyzer.summarize_constant(symbol_id: symbol_id, trail: @trail)
        @trail.depend_on(summary)
        type = summary.return_type
        type unless type.is_a?(Types::Unknown)
      end

      def constant_symbol(index, written)
        owner, _, bare = written.rpartition("::")
        owners = written.include?("::") ? [owner.empty? ? nil : @classes.resolve(owner, nesting: @frame.nesting).name] : [*@frame.nesting, nil]
        owners.lazy.map { |name| Index::SymbolId.new(kind: :constant, owner: name, name: bare, discriminator: nil) }
              .find { |symbol| !index.declarations_with_uri(symbol).empty? }
      end

      def declared_constant(written)
        resolved = @classes.resolve(written, nesting: @frame.nesting, lexical_only: @frame.singleton_body)
        value = @services.signatures&.constant_type(resolved.name)
        value && !value.is_a?(Types::Unknown) ? value : Types.class_object(resolved)
      end

      def eval_constant_write(node, env)
        target = node.type == :constant_write_node ? node.name.to_s : constant_name(node.target)
        previous = @assigned_constant
        @assigned_constant = target && qualify(target)
        eval_node(node.value, env)
      ensure
        @assigned_constant = previous
      end

      def qualify(written)
        return Index::SymbolId.bare_name(written) if written.start_with?("::")

        [@frame.nesting.first, written].compact.join("::")
      end

      def eval_namespace(node, env)
        eval_node(node.superclass, env) if node.is_a?(Prism::ClassNode) && node.superclass
        written = constant_name(node.constant_path)
        return Types::UNKNOWN unless written

        name = namespace_name(written)
        self_type = Types.class_object(Types::Nominal.new(name: name, rooted: true))
        @recorder.type(node.constant_path, self_type)
        eval_class_body(node, Frame.new(self_type: self_type, nesting: [name, *@frame.nesting],
                                        variables: variables_of(name, singleton: true), owner: name))
      end

      # `class A::B` written inside a namespace names the `A` that is
      # visible there, not one inside the enclosing class.
      def namespace_name(written)
        return Index::SymbolId.bare_name(written) if written.start_with?("::")
        return qualify(written) unless written.include?("::")

        head, rest = written.split("::", 2)
        "#{@classes.resolve(head, nesting: @frame.nesting).name}::#{rest}"
      end

      def eval_singleton_class(node, env)
        eval_node(node.expression, env)
        on_self = node.expression.is_a?(Prism::SelfNode)
        self_type = class_object_of(@frame.self_type) if on_self
        eval_class_body(node, Frame.new(self_type: self_type, nesting: @frame.nesting, singleton_body: true,
                                        variables: @frame.variables, owner: @frame.owner))
      end

      def eval_class_body(node, frame)
        in_frame(frame) do
          env = {}
          scoped(node.location.start_offset, node.location.end_offset, env) { eval_body(node.body, env) }
        end
        Types::UNKNOWN
      end

      def class_object_of(type)
        type.nil? || Types.class_object?(type) ? type : Types.class_object(type)
      end

      def variables_of(name, singleton:)
        @recorder.respond_to?(:variables_of) ? @recorder.variables_of(name, singleton: singleton) : nil
      end

      # A `def` evaluates to its name; its body belongs to whoever calls
      # it, so the recorder decides when that is read.
      def eval_def(node, env)
        gains(node.receiver, env) if node.receiver
        @recorder.method_definition(node, method_frame(node))
        Types.core("Symbol")
      end

      def method_frame(node)
        self_type, singleton =
          case node.receiver
          when nil
            @frame.singleton_body ? [@frame.self_type, true] : [instance_of_self, false]
          when Prism::SelfNode then [class_object_of(@frame.self_type), true]
          when Prism::ConstantReadNode, Prism::ConstantPathNode then [declared_constant(constant_name(node.receiver).to_s), true]
          else [Types::UNKNOWN, true]
          end
        inner, = Types.class_object_lookup(self_type)
        owner = Types.base_nominal(inner)&.name
        Frame.new(self_type: self_type, nesting: @frame.nesting, method_name: node.name, owner: owner,
                  singleton_body: @frame.singleton_body && node.receiver.nil?,
                  variables: owner && variables_of(owner, singleton: singleton))
      end

      def instance_of_self
        Types.class_object_lookup(@frame.self_type).first
      end

      # --- parameters and blocks ---------------------------------------

      # `known` is what a caller can say about them: a signature, or the
      # arguments of one particular call.
      def bind_parameters(parameters, env, known = {})
        return unless parameters

        parameters.requireds.each { |node| bind_required(node, known, env) }
        parameters.optionals.each do |node|
          bind_parameter(node, known[node.name] || defaulted(eval_node(node.value, env)), env)
        end
        rest = parameters.rest
        bind_parameter(rest, known[rest.name] || Types.array_of(Types::UNKNOWN), env) if named?(rest)
        parameters.posts.each { |node| bind_required(node, known, env) }
        parameters.keywords.each do |node|
          default = node.is_a?(Prism::OptionalKeywordParameterNode) ? defaulted(eval_node(node.value, env)) : Types::UNKNOWN
          bind_parameter(node, known[node.name] || default, env)
        end
        options = parameters.keyword_rest
        if named?(options)
          bind_parameter(options, known[options.name] || Types.hash_of(Types.core("Symbol"), Types::UNKNOWN), env)
        end
        block = parameters.block
        return unless named?(block)

        bind_parameter(block, known[block.name] || Types.normalize_union([Types.core("Proc"), Types::NIL]), env)
      end

      def named?(node) = node.respond_to?(:name) && !node.name.nil?

      def bind_required(node, known, env)
        return assign_targets(node, Types::UNKNOWN, env) if node.is_a?(Prism::MultiTargetNode)

        bind_parameter(node, known[node.name] || Types::UNKNOWN, env)
      end

      def bind_parameter(node, type, env)
        type = guessed(node.name, type)
        env[node.name] = type
        @recorder.type(node, type)
      end

      # A default says what the parameter is likely to be, not what a
      # caller may pass.
      def defaulted(type) = Types.normalize_union([type, Types::UNKNOWN])

      # Evaluates a block's body with `types` yielded to it, in `env`,
      # which the caller has already copied.
      def eval_block_body(node, types, env)
        before = @uses
        @uses ||= @services.guesses&.uses_in(node)
        bind_block_parameters(node, types, env)
        scoped(node.location.start_offset, node.location.end_offset, env) { eval_body(node.body, env) }
      ensure
        @uses = before
      end

      def bind_block_parameters(node, types, env)
        case (declared = node.parameters)
        when Prism::NumberedParametersNode
          given = spread(types, declared.maximum)
          (1..declared.maximum).each { |i| env[:"_#{i}"] = given[i - 1] || Types::UNKNOWN }
        when Prism::ItParametersNode then env[:it] = types.first || Types::UNKNOWN
        when Prism::BlockParametersNode
          bind_block_signature(declared.parameters, types, env) if declared.parameters
          declared.locals.each { |local| env[local.name] = Types::NIL }
        end
      end

      def bind_block_signature(parameters, types, env)
        requireds = parameters.requireds
        count = requireds.length + parameters.optionals.length + parameters.posts.length
        takes_many = count > 1 || (count == 1 && (parameters.rest || parameters.posts.any?))
        given = takes_many ? spread(types, count) : types
        requireds.each_with_index { |node, index| bind_block_parameter(node, given[index], env) }
        bind_parameters(parameters.copy(requireds: []), env,
                        parameters.optionals.each_with_index.to_h { |node, i| [node.name, given[requireds.length + i]] }.compact)
      end

      def bind_block_parameter(node, type, env)
        type ||= Types::UNKNOWN
        node.is_a?(Prism::MultiTargetNode) ? assign_targets(node, type, env) : bind_parameter(node, type, env)
      end

      # A block taking several parameters takes a single array apart.
      def spread(types, count)
        types.length == 1 && count > 1 ? destructure(types.first, count) : types
      end

      def parameter_nodes(block)
        declared = block.parameters
        return [] unless declared.is_a?(Prism::BlockParametersNode) && declared.parameters

        declared.parameters.requireds.select { |parameter| named?(parameter) } + declared.parameters.optionals
      end

      Exits = Struct.new(:nexts, :breaks)

      def with_loop
        exits = Exits.new([], [])
        @frame.loops.push(exits)
        yield exits
      ensure
        @frame.loops.pop
      end

      # Runs a body that may run any number of times: variables it changes
      # are, at its start, whatever they were before or whatever it left.
      # The second pass happens only when the first one changed something.
      def repeat(env)
        before = env.dup
        MAX_LOOP_PASSES.times do |pass|
          current = before.dup
          type = yield current
          joined = merged([before, current], before.keys).merge(assigned_members(before, current))
          return [type, current, joined] if joined == before || pass == MAX_LOOP_PASSES - 1 || @repeats >= MAX_NESTED_REPEATS

          before = joined
        end
      end

      # An instance variable first assigned inside a block is there for
      # whatever comes after, if the block ran.
      def assigned_members(before, current)
        current.reject { |name, _| before.key?(name) || !member?(name) }.to_h do |name, type|
          [name, Types.join([type, declared_member(name) || Types::UNKNOWN])]
        end
      end

      def repeated(env, &)
        @repeats += 1
        repeat(env, &)
      ensure
        @repeats -= 1
      end

      # Assignments a block made to variables outside it, which may or may
      # not have happened by the time the call returns.
      def merge_closure!(env, nested)
        env.each_key { |name| env[name] = Types.join([env[name], nested[name]]) if nested[name] && nested[name] != env[name] }
      end

      # --- calls -------------------------------------------------------

      def eval_call(node, env)
        return env[node.name] if node.variable_call? && env.key?(node.name)

        receiver = node.receiver && eval_node(node.receiver, env)
        call = build_call(node, env, receiver)
        return BOOLEAN if node.name == :! && node.receiver

        type = receiver.nil? && DIVERGING.include?(node.name) ? Types::NEVER : call_type(node, receiver, call, env)
        breaks = @breaks.delete(call.block) if call.block
        type = Types.join([type, *breaks]) if breaks&.any?
        grow_receiver(node, receiver, call, env)
        forget_nil_members(env) if receiver.nil? || node.receiver.is_a?(Prism::SelfNode)
        node.attribute_write? ? call.positionals.last || type : type
      end

      # `@buffer = nil; read; @buffer << line`: another method of the same
      # object may have filled it in. What it holds then is whatever the
      # class assigns it.
      def forget_nil_members(env) = env.delete_if { |name, type| type == Types::NIL && member?(name) }

      def call_type(node, receiver, call, env)
        return callable(node, call, env) if receiver.nil? && %i[lambda proc].include?(node.name) && call.block
        return endless(call) if receiver.nil? && node.name == :loop && call.block
        # Nobody writes `p` alone for the nil `Kernel#p` answers: it is a
        # name some block's `self` gives a meaning.
        return Types::UNKNOWN if receiver.nil? && node.name == :p && node.arguments.nil?

        target = receiver || implicit_receiver
        @recorder.call(node, target, call)
        if node.safe_navigation?
          answer = @calls.resolve(present_part(target), call)
          return maybe_nil?(target) ? Types.join([answer, Types::NIL]) : answer
        end

        answer = @calls.resolve(target, call)
        call.bare? && !call.block ? guessed(node.name, answer) : answer
      end

      def implicit_receiver
        @frame.self_type || Types.core("Object")
      end

      def endless(call)
        call.block.call([])
        @breaks[call.block]&.any? ? Types::NEVER : Types::UNKNOWN
      end

      def callable(node, call, env)
        return Types.core("Proc") unless node.block.is_a?(Prism::BlockNode)

        proc_type(parameter_nodes(node.block).map { Types::UNKNOWN }, call.block.call([]))
      end

      def build_call(node, env, receiver = nil, arguments: node.arguments)
        call = Call.new(name: node.name, implicit_self: node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode))
        (arguments&.arguments || []).each { |argument| add_argument(call, argument, env) }
        call.block = build_block(node, env, receiver)
        call
      end

      def add_argument(call, argument, env)
        case argument
        when Prism::SplatNode
          eval_node(argument, env)
          call.splat = true
        when Prism::ForwardingArgumentsNode
          call.splat = call.keyword_splat = true
        when Prism::KeywordHashNode
          fields = eval_node(argument, env).elements || {}
          argument.elements.each { |element| add_keyword(call, element, fields) }
        else
          type = eval_node(argument, env)
          return if call.splat

          call.positionals += [type]
          call.literal_arguments += [literal_value(argument)]
        end
      end

      def add_keyword(call, element, fields)
        unless element.is_a?(Prism::AssocNode) && element.key.is_a?(Prism::SymbolNode)
          call.keyword_splat = true
          return
        end
        name = element.key.unescaped.to_sym
        call.keywords = call.keywords.merge(name => fields[name] || Types::UNKNOWN)
      end

      def build_block(node, env, receiver)
        case (block = node.block)
        when Prism::BlockNode then literal_block(node, block, env, receiver)
        when Prism::BlockArgumentNode then argument_block(block, env)
        end
      end

      def literal_block(node, block, env, receiver)
        frame = block_frame(node, receiver)
        built = LiteralBlock.new do |types|
          in_frame(frame) do
            exits = nil
            type, nested, joined = repeated(env) do |current|
              with_loop do |inner|
                exits = inner
                Types.join([eval_block_body(block, types, current), *inner.nexts])
              end
            end
            joined.each { |name, value| env[name] = value }
            @breaks[built] = exits.breaks
            [type.is_a?(Types::Never) ? Types::UNKNOWN : type, parameter_nodes(block).map { |parameter| nested[parameter.name] }]
          end
        end
        built
      end

      # `self` inside the block, where that is not the `self` around it.
      def block_frame(node, receiver)
        if SELF_IS_AN_INSTANCE.include?(node.name) && receiver.nil?
          return @frame.with_self(instance_of_self)
        end
        return @frame.with_self(receiver) if receiver && SELF_IS_THE_RECEIVER.include?(node.name)

        return @frame unless class_factory?(node, receiver)

        assigned = @assigned_constant
        # A class with no name to look anything up by.
        return Frame.new(self_type: Types::UNKNOWN, nesting: @frame.nesting) unless assigned

        self_type = Types.class_object(Types::Nominal.new(name: assigned, rooted: true))
        Frame.new(self_type: self_type, nesting: @frame.nesting, owner: assigned,
                  variables: variables_of(assigned, singleton: true))
      end

      def class_factory?(node, receiver)
        return false unless Types.class_object?(receiver)

        @calls.anonymous_class_factory?(receiver.type_arg, node.name)
      end

      def argument_block(node, env)
        expression = node.expression
        return CallableBlock.new { Types::UNKNOWN } unless expression

        if expression.is_a?(Prism::SymbolNode)
          name = expression.unescaped.to_sym
          return CallableBlock.new do |types|
            call = Call.simple(name, types.drop(1))
            @recorder.call(expression, types.first, call) if types.first
            @calls.resolve(types.first, call)
          end
        end

        if (name = method_reference(expression))
          target = implicit_receiver
          eval_node(expression, env)
          return CallableBlock.new { |types| @calls.resolve(target, Call.new(name: name, positionals: types, implicit_self: true)) }
        end

        type = eval_node(expression, env)
        CallableBlock.new { |types| @calls.resolve(type, Call.simple(:call, types)) }
      end

      # `method(:name)`, called on nothing.
      def method_reference(node)
        return nil unless node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name == :method

        argument = node.arguments&.arguments&.first
        argument.unescaped.to_sym if argument.is_a?(Prism::SymbolNode)
      end

      # `list << x` tells the variable holding `list` about `x`.
      def grow_receiver(node, receiver, call, env)
        return gains(node.receiver, env) if call.name == :extend && !call.bare?

        name = variable_name(node.receiver)
        return unless name

        type = @containers.grown(receiver, call)
        return unless type

        type = Types.bounded(type)
        env[name] = type
        @frame.record_write(name, type) if member?(name)
      end

      # One object made to answer more than its class does.
      def gains(node, env)
        name = variable_name(node)
        return unless name && !Types.class_object?(env[name])

        env[name] = Types.join([read_variable(name, env), Types::UNKNOWN])
        @frame.record_write(name, env[name]) if member?(name)
      end

      def variable_name(node)
        case node
        when Prism::LocalVariableReadNode, Prism::InstanceVariableReadNode, Prism::ClassVariableReadNode then node.name
        end
      end

      def eval_yield(node, env)
        call = Call.new(name: :yield)
        (node.arguments&.arguments || []).each { |argument| add_argument(call, argument, env) }
        @frame.yields << call.positionals unless call.splat
        Types::BLOCK_RESULT
      end

      def eval_super(node, env)
        forwarding = node.is_a?(Prism::ForwardingSuperNode)
        call = Call.new(name: @frame.method_name || :super, implicit_self: true)
        if forwarding
          call.splat = call.keyword_splat = true
        else
          (node.arguments&.arguments || []).each { |argument| add_argument(call, argument, env) }
        end
        call.block = literal_block_for_super(node, env)
        type = if @frame.method_name && @frame.owner && @frame.self_type
                 @calls.resolve_super(@frame.self_type, @frame.owner, call)
               end
        call.block.call([]) if call.block && !call.block.called?
        type || Types::UNKNOWN
      end

      def literal_block_for_super(node, env)
        case (block = node.block)
        when Prism::BlockNode
          LiteralBlock.new do |types|
            nested = env.dup
            [with_loop { eval_block_body(block, types, nested) }, []]
          end
        when Prism::BlockArgumentNode then argument_block(block, env)
        end
      end

      def eval_call_write(node, env)
        receiver = node.receiver ? eval_node(node.receiver, env) : implicit_receiver
        existing = @calls.resolve(present_part(receiver), Call.simple(node.read_name))
        combine_write(existing, node, env)
      end

      def eval_index_write(node, env)
        receiver = node.receiver ? eval_node(node.receiver, env) : implicit_receiver
        call = Call.new(name: :[])
        (node.arguments&.arguments || []).each { |argument| add_argument(call, argument, env) }
        type = combine_write(@calls.resolve(receiver, call), node, env)
        write = Call.new(name: :[]=, positionals: [*call.positionals, type], literal_arguments: call.literal_arguments)
        grow_receiver(node, receiver, write, env)
        type
      end

      def combine_write(existing, node, env)
        case node
        when Prism::CallOperatorWriteNode, Prism::IndexOperatorWriteNode then operate(existing, node, env)
        when Prism::CallOrWriteNode, Prism::IndexOrWriteNode
          Types.join([truthy_part(existing), eval_node(node.value, env)])
        else Types.join([falsy_part(existing), eval_node(node.value, env)])
        end
      end

      # --- control flow ------------------------------------------------

      Branch = Struct.new(:type, :env) do
        def ended? = type.is_a?(Types::Never)
      end

      # `env` becomes what holds after any of `branches`, leaving out the
      # ones control never comes back from.
      def join_branches(env, branches)
        live = branches.reject(&:ended?)
        merge!(env, live.map(&:env)) unless live.empty?
        Types.join(branches.map(&:type))
      end

      def merge!(env, envs)
        env.replace(merged(envs, envs.flat_map(&:keys).uniq))
      end

      # A local a branch never assigned is nil there; an instance variable
      # it never assigned is whatever the class says.
      def merged(envs, names)
        names.to_h do |name|
          types = envs.map { |env| env.fetch(name) { member?(name) ? declared_member(name) || Types::NIL : Types::NIL } }
          [name, types.uniq.length == 1 ? types.first : Types.join(types)]
        end
      end

      def eval_conditional(node, env)
        eval_node(node.predicate, env)
        positive = node.is_a?(Prism::IfNode)
        otherwise = positive ? node.subsequent : node.else_clause
        taken = branch(node.statements, narrowed(env, node.predicate, positive), region: then_region(node, otherwise))
        skipped = narrowed(env, node.predicate, !positive)
        other = otherwise.is_a?(Prism::ElseNode) ? else_branch(otherwise, skipped) : branch(otherwise, skipped)
        join_branches(env, [taken, other])
      end

      # From the end of the condition to whatever closes the branch, so a
      # cursor on an empty line inside it sees what the condition proved.
      def then_region(node, otherwise)
        finish = otherwise&.location&.start_offset || node.end_keyword_loc&.start_offset
        finish && node.predicate.location.end_offset < finish ? [node.predicate.location.end_offset, finish] : nil
      end

      def branch(node, env, region: nil)
        type = region ? scoped(*region, env) { eval_body(node, env) } : eval_body(node, env)
        Branch.new(type, env)
      end

      # One clause of a `case` or a `begin`, up to where the next begins.
      def clause_branch(clause, following, closing, env)
        finish = until_next(clause, following&.location, closing)
        branch(clause.statements, env, region: [clause.location.start_offset, finish])
      end

      def else_branch(node, env)
        type = scoped(node.location.start_offset, node.location.end_offset, env) { eval_body(node.statements, env) }
        @recorder.type(node, type)
        Branch.new(type, env)
      end

      def eval_and(node, env)
        left = eval_node(node.left, env)
        right_env = narrowed(env, node.left, true)
        right = eval_node(node.right, right_env)
        skipped = Branch.new(falsy_part(left), narrowed(env, node.left, false))
        join_branches(env, [Branch.new(right, right_env), skipped])
        return left if left == Types::NIL

        # An unknown value that failed is far likelier nil than false.
        failed = left.is_a?(Types::Unknown) ? Types::NIL : falsy_part(left)
        Types.join([failed, right])
      end

      def eval_or(node, env)
        left = eval_node(node.left, env)
        right_env = narrowed(env, node.left, false)
        right = eval_node(node.right, right_env)
        skipped = Branch.new(truthy_part(left), narrowed(env, node.left, true))
        join_branches(env, [Branch.new(right, right_env), skipped])
        always_truthy?(left) ? left : Types.join([truthy_part(left), right])
      end

      def eval_case(node, env)
        subject = node.predicate && eval_node(node.predicate, env)
        remaining = env.dup
        branches = node.conditions.each_with_index.map do |clause, index|
          clause.conditions.each { |condition| eval_node(condition, remaining) }
          taken = narrowed_by_when(remaining, node.predicate, subject, clause, true)
          remaining = narrowed_by_when(remaining, node.predicate, subject, clause, false)
          clause_branch(clause, node.conditions[index + 1] || node.else_clause, node.end_keyword_loc, taken)
        end
        branches << else_or_nothing(node, remaining)
        join_branches(env, branches)
      end

      def else_or_nothing(node, env)
        node.else_clause ? else_branch(node.else_clause, env) : Branch.new(Types::NIL, env)
      end

      def eval_while(node, env)
        positive = node.is_a?(Prism::WhileNode)
        exits = nil
        _, last, joined = repeated(env) do |current|
          eval_node(node.predicate, current)
          body = narrowed(current, node.predicate, positive)
          with_loop do |inner|
            exits = inner
            starts = [node.predicate.location.end_offset, node.location.end_offset].min
            scoped(starts, node.location.end_offset, body) { eval_body(node.statements, body) }
          end
          current.replace(merged([current, body], (current.keys + body.keys).uniq))
          Types::NIL
        end
        after = merged([joined, last], joined.keys | last.keys)
        env.replace(exits.breaks.empty? ? narrowed(after, node.predicate, !positive) : after)
        Types.join([Types::NIL, *exits.breaks])
      end

      def eval_for(node, env)
        collection = eval_node(node.collection, env)
        element = @calls.element_type(collection)
        exits = nil
        _, nested, = repeated(env) do |current|
          assign_target(node.index, element, current)
          with_loop do |inner|
            exits = inner
            scoped(node.collection.location.end_offset, node.location.end_offset, current) do
              eval_body(node.statements, current)
            end
          end
          Types::NIL
        end
        merge!(env, [env.dup, nested])
        Types.join([collection, *exits.breaks])
      end

      def eval_begin(node, env)
        before = env.dup
        finish = until_next(node, node.rescue_clause&.location, node.else_clause&.location,
                            node.ensure_clause&.location, node.end_keyword_loc)
        body = branch(node.statements, env.dup, region: [node.location.start_offset, finish])
        if node.else_clause && !body.ended?
          body = else_branch(node.else_clause, body.env)
        end
        rescued = []
        clause = node.rescue_clause
        while clause
          rescued << eval_rescue(node, clause, merged([before, body.env], (before.keys + body.env.keys).uniq))
          clause = clause.subsequent
        end
        type = join_branches(env, [body, *rescued])
        ensured = node.ensure_clause
        scoped(ensured.location.start_offset, ensured.location.end_offset, env) { eval_body(ensured.statements, env) } if ensured
        type
      end

      def eval_rescue(node, clause, env)
        types = clause.exceptions.map { |exception| exception_type(exception, env) }
        raised = types.empty? ? STANDARD_ERROR : Types.normalize_union(types)
        assign_target(clause.reference, raised, env) if clause.reference
        following = clause.subsequent || node.else_clause || node.ensure_clause
        clause_branch(clause, following, node.end_keyword_loc, env)
      end

      def exception_type(node, env)
        if node.is_a?(Prism::SplatNode)
          eval_node(node, env)
          return STANDARD_ERROR
        end
        type = eval_node(node, env)
        Types.class_object?(type) ? type.type_arg : STANDARD_ERROR
      end

      def eval_rescue_modifier(node, env)
        body = branch(node.expression, env.dup)
        join_branches(env, [body, branch(node.rescue_expression, env.dup)])
      end

      def eval_return(node, env)
        @frame.returns << exit_value(node, env)
        Types::NEVER
      end

      def eval_break(node, env)
        value = exit_value(node, env)
        @frame.loops.last&.breaks&.push(value)
        Types::NEVER
      end

      def eval_next(node, env)
        value = exit_value(node, env)
        @frame.loops.last&.nexts&.push(value)
        Types::NEVER
      end

      def exit_value(node, env)
        values = node.arguments&.arguments || []
        types = values.map { |value| eval_node(value, env) }
        return Types::NIL if types.empty?
        return types.first if types.length == 1 && !values.first.is_a?(Prism::SplatNode)
        return Types.array_of(Types::UNKNOWN) if values.any?(Prism::SplatNode)

        Types.array_of(Types.normalize_union(types), elements: types)
      end
    end
  end
end
