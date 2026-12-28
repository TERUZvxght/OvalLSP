# frozen_string_literal: true

require "monitor"
require "prism"
require_relative "../types"
require_relative "evaluator"
require_relative "member_variables"
require_relative "parameter_types"

module Ovallsp
  module Inference
    # Every answer about one version of one document, from evaluating it
    # once. The file and its class bodies are read straight away; a method
    # body is read the first time a question lands inside it or a sibling
    # needs to know what it assigns.
    #
    # Shared between threads: a hover and a diagnostics run may ask the
    # same analysis at the same time.
    class FileAnalysis
      # `writes` is what an earlier reading of it assigned, which stands
      # for it while it is read again.
      Definition = Struct.new(:node, :frame, :state, :writes) do
        def waiting? = %i[unread again].include?(state)
      end
      ScopeEntry = Data.define(:from, :to, :env, :frame)

      # Nodes whose value is nothing a reader standing on them means.
      CONTAINERS = [Prism::ProgramNode, Prism::StatementsNode, Prism::DefNode, Prism::ClassNode, Prism::ModuleNode,
                    Prism::SingletonClassNode, Prism::ArgumentsNode].freeze

      # Per method body, so one enormous method cannot silence the rest.
      DEFAULT_STEPS = 30_000

      attr_reader :uri, :root, :failures

      def initialize(uri:, root:, services:, initial_env: {}, max_steps: DEFAULT_STEPS, followed_steps: nil)
        @uri = uri
        @root = root
        @services = services
        @max_steps = max_steps
        @allowance = followed_steps ? Budget.brief(followed_steps) : {}
        @types = {}.compare_by_identity
        @calls = {}.compare_by_identity
        @scopes = []
        @definitions = []
        @class_frames = []
        @classes = Classes.new(services)
        @trail = new_trail
        @members = MemberVariables.new(services: services, trail: @trail, local: self)
        @monitor = Monitor.new
        @initial_env = initial_env.transform_keys(&:to_sym)
        @started = false
        @failures = []
      end

      def type_at(offset)
        @monitor.synchronize do
          prepare(offset)
          readable(node_at(offset))
        end
      end

      # The receiver's type and the Inference::Call a call node was last
      # evaluated as, or nil for one nothing reaches. Everything in the
      # file is evaluated first.
      def call_at(node)
        @monitor.synchronize do
          prepare_all
          @calls[node]
        end
      end

      def receiver_of_span(start_offset, end_offset)
        @monitor.synchronize do
          prepare_all
          @calls[node_spanning(start_offset, end_offset)]&.first
        end
      end

      def type_of_span(start_offset, end_offset)
        @monitor.synchronize do
          prepare(end_offset)
          node = node_spanning(start_offset, end_offset)
          node ? presentable(@types[node]) : Types::UNKNOWN
        end
      end

      # The variables visible at `offset` and the frame around it, or nil
      # outside any code.
      def scope_at(offset)
        @monitor.synchronize do
          prepare(offset)
          @scopes.each_with_index.select { |scope, _| scope.from <= offset && offset <= scope.to }
                 .max_by { |scope, index| [scope.from, index] }&.first
        end
      end

      def member_types(scope)
        @monitor.synchronize do
          variables = scope.frame.variables
          names = variables ? variables.names : []
          names.to_h { |name| [name.to_sym, variables.type_of(name.to_sym) || Types::UNKNOWN] }
        end
      end

      # --- what the evaluator reports -----------------------------------

      def type(node, type)
        @types[node] = type
      end

      def call(node, receiver, call)
        @calls[node] = [receiver, call]
      end

      def scope(from, to, env, frame)
        @scopes << ScopeEntry.new(from: from, to: to, env: env.dup, frame: frame)
        @class_frames << frame if frame.method_name.nil? && frame.owner && !@class_frames.last.equal?(frame)
      end

      def method_definition(node, frame)
        return if @definitions.any? { |definition| definition.node.equal?(node) }

        @definitions << Definition.new(node, frame, :unread)
      end

      def variables_of(owner, singleton:) = @members.scope(owner, singleton: singleton)

      # --- what MemberVariables asks ------------------------------------

      def member_assignments(owner, name, singleton)
        key = name.to_sym
        each_definition(owner, singleton) do |definition|
          next unless definition.node.slice.then { |text| text.include?(name) && MemberVariables.assigns?(text, name) }

          read(definition) if definition.state == :unread
          @trail.cut_short(:recursive_widened) if definition.writes.nil?
          types = (definition.writes || definition.frame.variable_writes)[key]
          yield types.dup if types
        end
        class_body_writes(owner, singleton) { |writes| yield writes[key].dup if writes[key] }
      end

      def member_names(owner, singleton)
        names = []
        each_definition(owner, singleton) do |definition|
          names.concat(definition.node.slice.scan(MemberVariables::WRITTEN_NAME).flatten)
        end
        class_body_writes(owner, singleton) { |writes| names.concat(writes.keys.map(&:to_s)) }
        names.uniq
      end

      # Reads all of it, for whoever asks next.
      def read_through = @monitor.synchronize { prepare_all }

      private

      def new_trail = Trail.new(budget: Budget.new(@max_steps, **@allowance))

      def each_definition(owner, singleton)
        @definitions.dup.each do |definition|
          frame = definition.frame
          next unless frame.owner == owner && Types.class_object?(frame.self_type) == singleton

          yield definition
        end
      end

      def class_body_writes(owner, singleton)
        @class_frames.uniq.each do |frame|
          next unless frame.owner == owner

          yield frame.block_writes
          yield frame.variable_writes if singleton
        end
      end

      def prepare(offset)
        start
        while (definition = @definitions.find { |d| d.waiting? && covers?(d.node, offset) })
          read(definition)
        end
      end

      def prepare_all
        start
        while (definition = @definitions.find(&:waiting?))
          read(definition)
        end
      end

      def start
        return if @started

        @started = true
        with_trail do |trail|
          frame = Frame.new
          env = @initial_env.dup
          scope(0, Float::INFINITY, env, frame)
          evaluator(trail, frame).eval_node(@root, env)
        end
      end

      # A method read while something it reads was still being worked out
      # has seen part of the answer, so what it shows is read once more.
      def read(definition)
        first = definition.writes.nil?
        definition.state = :reading
        definition.frame.variable_writes.clear
        partial = false
        with_trail do |trail|
          known = ParameterTypes.declared(@services.signatures, symbol_of(definition), definition.node.parameters)
          evaluator(trail, definition.frame).eval_method(definition.node, parameter_types: known)
          partial = trail.status == :recursive_widened
        end
      ensure
        definition.writes = definition.frame.variable_writes.dup
        definition.state = partial && first ? :again : :read
      end

      def symbol_of(definition)
        frame = definition.frame
        return nil unless frame.owner

        kind = Types.class_object?(frame.self_type) ? :singleton_method : :instance_method
        Index::SymbolId.new(kind: kind, owner: frame.owner, name: definition.node.name.to_s, discriminator: nil)
      end

      def with_trail
        previous = @trail
        @trail = new_trail
        @members.trail = @trail
        yield @trail
      rescue BudgetExceeded
        nil
      rescue *FAILURES => e
        # Contained to the one body it happened in: everything unread there
        # stays unknown, and `failures` says why.
        @failures << e
        nil
      ensure
        @trail = previous
        @members.trail = previous
      end

      def evaluator(trail, frame)
        Evaluator.new(services: @services, trail: trail, frame: frame, recorder: self, classes: @classes)
      end

      def covers?(node, offset)
        node.location.start_offset <= offset && offset <= node.location.end_offset
      end

      def readable(node)
        return Types::UNKNOWN if node.nil? || CONTAINERS.include?(node.class)

        presentable(@types[node])
      end

      # What the evaluator uses among itself is not a type of the program.
      def presentable(type)
        return Types::UNKNOWN if type.nil? || type.is_a?(Types::Never)

        Types.substitute(type, {})
      end

      # The innermost node at `offset`. A cursor just after `user` in
      # `user.name` is on the receiver, so ends count as inside and a
      # call's receiver is asked before the call.
      def node_at(offset)
        node = @root
        while (child = children(node).find { |candidate| covers?(candidate, offset) && !closes?(candidate, offset) })
          node = child
        end
        node
      end

      # Just after the `end` of a block is after the call, not in the block.
      def closes?(node, offset) = node.is_a?(Prism::BlockNode) && node.location.end_offset == offset

      # The outermost expression spanning exactly the given range. An
      # argument list of one is as wide as its argument.
      def node_spanning(start_offset, end_offset)
        node = @root
        until node.nil? || (node.location.start_offset == start_offset && node.location.end_offset == end_offset &&
                            !CONTAINERS.include?(node.class))
          node = children(node).find do |child|
            child.location.start_offset <= start_offset && end_offset <= child.location.end_offset
          end
        end
        node
      end

      def children(node)
        # `_1` and `it` have a parameter list as wide as the block they are in.
        return [node.body].compact if node.is_a?(Prism::BlockNode) && !node.parameters.is_a?(Prism::BlockParametersNode)
        return node.compact_child_nodes unless node.is_a?(Prism::CallNode)

        [node.receiver, node.block, node.arguments].compact
      end
    end
  end
end
