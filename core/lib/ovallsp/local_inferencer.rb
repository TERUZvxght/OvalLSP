# frozen_string_literal: true

require "prism"
require_relative "types"
require_relative "models/model_registry"
require_relative "semantic/generic_rule_registry"
require_relative "semantic/receiver_resolution"
require_relative "inference/file_analysis"
require_relative "inference/services"

module Ovallsp
  # Answers questions about the types in one document: what is at a
  # position, what a range evaluates to, which variables are in scope.
  #
  # The work is `Inference::FileAnalysis`'s, which evaluates a document
  # once and answers from what it recorded; this keeps the last few of
  # those and turns editor positions into offsets. An analysis is reused
  # while the text, the variables a template was given and every index it
  # read are unchanged.
  class LocalInferencer
    MAX_STEPS = Inference::FileAnalysis::DEFAULT_STEPS
    # A keystroke asks about one document several times over; switching
    # between a handful of tabs should not start again.
    MAX_ANALYSES = 4

    def initialize(max_steps: MAX_STEPS, model_registry: Models::ModelRegistry.new, generic_rules: nil,
                   method_resolver: nil, method_analyzer: nil, signatures: nil, observation_store: nil,
                   workspace_index: nil, hierarchy_index: nil, guessing: false)
      @max_steps = max_steps
      @services = Inference::Services.new(
        model_registry: model_registry, generic_rules: generic_rules || self.class.default_generic_rules,
        method_resolver: method_resolver, method_analyzer: method_analyzer, signatures: signatures,
        observation_store: observation_store, workspace_index: workspace_index, hierarchy_index: hierarchy_index
      )
      @services = @services.guessing if guessing
      @analyses = {}
      @mutex = Mutex.new
    end

    attr_reader :services

    def self.default_generic_rules = Semantic::BuiltInGenericRules.registry

    # What is nameable at a position: the local and instance variables
    # visible there, by name, and the type of `self`.
    #
    # `self_type` is nil at the top level of a file, where there is no
    # enclosing class to offer members from first. `implicit_self_type` is
    # what a bare call's receiver is, which there is an `Object`:
    #
    #   $ ruby -e 'p self.class'
    #   # => Object
    #   # ruby 3.4.10
    Scope = Data.define(:locals, :self_type, :ivars) do
      def initialize(ivars: {}, **rest) = super(ivars: ivars, **rest)

      def implicit_self_type = self_type || Types::Nominal.new(name: "Object")
    end

    # `initial_env` is the variables a document is given rather than
    # assigns: an ERB template's instance variables come from the action
    # that renders it.
    def scope_at(document, position, initial_env: {}, max_steps: nil, followed_steps: nil)
      analysis = analysis_of(document, initial_env, max_steps, followed_steps)
      found = analysis.scope_at(document.position_to_byte_offset(position))
      return Scope.new(locals: {}, self_type: nil) unless found

      ivars, locals = found.env.partition { |name, _| name.start_with?("@") }.map(&:to_h)
      Scope.new(locals: locals.transform_keys(&:to_s), self_type: found.frame.self_type,
                ivars: analysis.member_types(found).merge(ivars).transform_keys(&:to_s))
    rescue StandardError
      Scope.new(locals: {}, self_type: nil)
    end

    # The type of the innermost expression at `position`.
    def infer_at(document, position, initial_env: {}, max_steps: nil, followed_steps: nil)
      analysis_of(document, initial_env, max_steps, followed_steps).type_at(document.position_to_byte_offset(position))
    rescue StandardError
      Types::UNKNOWN
    end

    # The type of the expression spanning exactly `range`, for a caller
    # that already knows which one it means: the innermost expression at
    # the end of `make 1` is the `1`.
    def infer_span(document, range, initial_env: {}, max_steps: nil)
      start_offset = document.position_to_byte_offset(range[:start])
      end_offset = document.position_to_byte_offset(range[:end])
      return Types::UNKNOWN unless start_offset && end_offset

      analysis_of(document, initial_env, max_steps).type_of_span(start_offset, end_offset)
    rescue StandardError
      Types::UNKNOWN
    end

    # What the `:name` of `map(&:name)`, at `range`, is sent to.
    def yielded_to(document, range, initial_env = {})
      analysis_of(document, initial_env).receiver_of_span(document.position_to_byte_offset(range[:start]),
                                             document.position_to_byte_offset(range[:end]))
    rescue StandardError
      nil
    end

    # What changes whenever an answer might.
    def generation = @services.generation

    # The recorded evaluation of `document`, for a reader that wants more
    # than one answer from it.
    # `followed_steps` is how far to follow what it calls, for one that is
    # wanted soon rather than whole.
    def analysis_of(document, initial_env = {}, max_steps = nil, followed_steps = nil)
      steps = max_steps || @max_steps
      key = [document.uri, document.text, initial_env, steps, followed_steps, @services.generation]
      @mutex.synchronize do
        found = @analyses.delete(key) || Inference::FileAnalysis.new(
          uri: document.uri, root: Prism.parse(UnfinishedLine.finish(document).text).value, services: @services,
          initial_env: initial_env, max_steps: steps, followed_steps: followed_steps
        )
        @analyses.shift while @analyses.size >= MAX_ANALYSES
        @analyses[key] = found
      end
    end

    # Lets go of those that were wanted soon.
    def forget_hurried = @mutex.synchronize { @analyses.reject! { |key, _| key[4] } }

    # Lets go of every evaluation, one that was left half way among them.
    def forget = @mutex.synchronize { @analyses.clear }

    # The instance variables `method_node` leaves assigned, starting from
    # `initial_env`: how a view learns what its action gave it.
    def infer_ivars_for_method_node(method_node, initial_env: {}, self_type_name:, reset_budget: true)
      given = initial_env.select { |name, _| name.start_with?("@") }.transform_keys(&:to_sym)
      return given unless method_node&.body

      begin_ivar_inference if reset_budget
      evaluate_action(method_node, given, Semantic::ReceiverResolution.canonical_receiver_name(self_type_name))
    rescue StandardError
      given
    end

    # Opens one request that the `#infer_ivars_for_method_node` calls
    # following it share: a controller's callback chain and its action are
    # one answer rather than several.
    def begin_ivar_inference
      @ivar_budget = Inference::Budget.new(@max_steps)
    end

    def method_nodes(document, owner_name:)
      locator = MethodMapLocator.new(owner_name)
      Prism.parse(document.text).value.accept(locator)
      locator.nodes
    rescue StandardError
      {}
    end

    def before_action_operations(document, owner_name:, action_name:)
      finder = BeforeActionFinder.new(owner_name, action_name.to_s)
      Prism.parse(document.text).value.accept(finder)
      finder.operations
    rescue StandardError
      []
    end

    def static_render_target_for_node(method_node)
      return nil unless method_node&.body

      RenderTargetFinder.new.tap { |finder| method_node.body.accept(finder) }.target
    rescue StandardError
      nil
    end

    # Every instance variable `document` assigns anywhere, however it does.
    #
    # Syntactic, because this answers "was it assigned at all" for the
    # unassigned-variable check rather than "what type does it have". It
    # raises on a document it cannot read: an empty list would say the
    # document assigns nothing, and every variable it does assign would
    # then be reported (`024.122`).
    def assigned_ivar_names(document)
      collector = Diagnostics::Engine::IvarWriteCollector.new
      Prism.parse(document.text).value.accept(collector)
      collector.names.uniq
    end

    # Receiverless calls made directly in `owner_name`'s class body --
    # not inside its method bodies, where a same-named call is an ordinary
    # call rather than a class-level declaration.
    #
    # `BeforeActionFinder` walks the same statements looking for the two
    # names it models; this reports all of them, so a caller can ask the
    # different question of whether anything *unmodelled* is there.
    def class_body_call_names(document, owner_name:) = class_body_calls(document, owner_name).names

    # The methods its callbacks name.
    def callback_names(document, owner_name:) = class_body_calls(document, owner_name).callbacks

    private

    def class_body_calls(document, owner_name)
      ClassBodyCallFinder.new(owner_name).tap { |finder| Prism.parse(document.text).value.accept(finder) }
    end

    def evaluate_action(method_node, env, owner)
      trail = Inference::Trail.new(budget: @ivar_budget ||= Inference::Budget.new(@max_steps))
      members = Inference::MemberVariables.new(services: @services, trail: trail)
      frame = Inference::Frame.new(
        self_type: Types::Nominal.new(name: owner), nesting: enclosing_names(owner), owner: owner,
        method_name: method_node.name, variables: members.scope(owner, singleton: false)
      )
      Inference::Evaluator.new(services: @services, trail: trail, frame: frame).eval_node(method_node.body, env)
      env.select { |name, _| name.start_with?("@") }
    rescue Inference::BudgetExceeded
      env.select { |name, _| name.start_with?("@") }
    end

    def enclosing_names(owner)
      parts = owner.split("::")
      parts.length.downto(1).map { |length| parts.first(length).join("::") }
    end

    class MethodMapLocator < Prism::Visitor
      attr_reader :nodes

      def initialize(owner_name)
        super()
        @owner_name = owner_name
        @owner_stack = []
        @nodes = {}
      end

      def visit_module_node(node) = visit_namespace(node)
      def visit_class_node(node) = visit_namespace(node)

      # A `class << self` body's receiverless defs are singleton methods,
      # not this owner's instance methods, so the whole node is skipped.
      def visit_singleton_class_node(node) = nil

      def visit_def_node(node)
        return unless node.receiver.nil? && @owner_stack.last == @owner_name

        # Last definition wins, as Ruby itself resolves a redefined
        # method -- and as `contributing_actions` already reads visibility
        # from the last matching declaration. `||=` kept the *first* body
        # while visibility came from the last one, so a redefined action
        # could be described by two different declarations at once.
        @nodes[node.name.to_s] = node
      end

      private

      def visit_namespace(node)
        @owner_stack.push(qualify(node.constant_path.full_name))
        node.compact_child_nodes.each { |child| child.accept(self) }
      ensure
        @owner_stack.pop
      end

      def qualify(local_path)
        Index::SymbolId.qualify_within(@owner_stack.last, local_path)
      end
    end
    private_constant :MethodMapLocator

    # Finds the first literal-argument `render` call (no receiver) in a
    # method body. Dynamic render targets (interpolated strings, variables)
    # are intentionally left unresolved.
    class RenderTargetFinder < Prism::Visitor
      attr_reader :target

      def visit_call_node(node)
        return super if @target
        return super unless node.receiver.nil? && node.name == :render

        arg = node.arguments&.arguments&.first
        case arg
        when Prism::SymbolNode then @target = arg.value.to_s
        when Prism::StringNode then @target = arg.unescaped
        end

        super
      end
    end
    private_constant :RenderTargetFinder

    # Every receiverless call made directly in the requested class body.
    # `BeforeActionFinder` below walks the same statements looking for the
    # two names it models; this reports all of them, so a caller can ask
    # whether anything *unmodelled* is there.
    class ClassBodyCallFinder < Prism::Visitor
      attr_reader :names, :callbacks

      def initialize(owner_name)
        super()
        @owner_name = owner_name
        @owner_stack = []
        @names = []
        @callbacks = []
      end

      def visit_module_node(node) = visit_namespace(node)
      def visit_class_node(node) = visit_namespace(node)

      private

      def visit_namespace(node)
        @owner_stack.push(Index::SymbolId.qualify_within(@owner_stack.last, node.constant_path.full_name))
        if @owner_stack.last == @owner_name
          node.body&.body&.each do |statement|
            record(statement) if statement.is_a?(Prism::CallNode) && statement.receiver.nil?
          end
        else
          node.compact_child_nodes.each { |child| child.accept(self) }
        end
      ensure
        @owner_stack.pop
      end

      # Of `before_action :authenticate, only: :show`, `authenticate`.
      def record(statement)
        @names << statement.name.to_s
        return if !statement.name.end_with?("_action") || statement.name.start_with?("skip_")

        @callbacks.concat(statement.arguments&.arguments.to_a.grep(Prism::SymbolNode).map(&:unescaped))
      end
    end
    private_constant :ClassBodyCallFinder

    # Extracts receiver-less before_action declarations directly from the
    # requested class body. This intentionally does not descend into
    # method bodies or nested namespaces, where a same-named call is not a
    # Rails controller callback declaration.
    class BeforeActionFinder < Prism::Visitor
      attr_reader :operations

      def initialize(owner_name, action_name)
        super()
        @owner_name = owner_name
        @action_name = action_name
        @owner_stack = []
        @operations = []
      end

      def visit_module_node(node) = visit_namespace(node)
      def visit_class_node(node) = visit_namespace(node)

      private

      def visit_namespace(node)
        @owner_stack.push(qualify(node.constant_path.full_name))
        if @owner_stack.last == @owner_name
          node.body&.body&.each { |statement| record(statement) }
        else
          node.compact_child_nodes.each { |child| child.accept(self) }
        end
      ensure
        @owner_stack.pop
      end

      def qualify(local_path)
        Index::SymbolId.qualify_within(@owner_stack.last, local_path)
      end

      def record(node)
        return unless node.is_a?(Prism::CallNode) && node.receiver.nil?
        return unless %i[before_action skip_before_action].include?(node.name)

        arguments = node.arguments&.arguments || []
        # Not `pop`: that array belongs to Prism, so consuming the options
        # here destroyed the declaration's own `only:`/`except:` selector
        # in the tree. Every caller re-parses today, which is the only
        # reason it never showed -- and that is the callers' property, not
        # this method's.
        options = arguments.last.is_a?(Prism::KeywordHashNode) ? arguments.last : nil
        arguments = arguments[0...-1] if options
        selector = selector_status(options)
        return if selector == :excluded

        names = arguments.filter_map { |argument| literal_name(argument) }
        # A dynamic callback name makes the declaration only partially
        # understood. Ignore the declaration rather than silently applying
        # just the literal subset with misleading certainty.
        return unless names.length == arguments.length

        if node.name == :skip_before_action
          # An unresolved conditional skip may execute. Removing the
          # callback is conservative: retaining its ivars would claim
          # they definitely exist on a path where Rails may skip it.
          names.each { |name| @operations << [:skip, name] }
        elsif selector == :unresolved
          return
        else
          names.each { |name| @operations << [:add, name] }
        end
      end

      def selector_status(options)
        return :applicable unless options

        selectors = {}
        options.elements.each do |element|
          return :unresolved unless element.is_a?(Prism::AssocNode)

          key = literal_name(element.key)
          # Conditions cannot be evaluated statically. Treat the whole
          # declaration as unresolved instead of applying a callback that
          # may be disabled at runtime.
          return :unresolved unless %w[only except].include?(key)

          values = literal_names(element.value)
          return :unresolved unless values

          selectors[key] = values
        end

        return :excluded if selectors["only"] && !selectors["only"].include?(@action_name)
        return :excluded if selectors["except"]&.include?(@action_name)

        :applicable
      end

      def literal_names(node)
        elements = node.is_a?(Prism::ArrayNode) ? node.elements : [node]
        names = elements.filter_map { |element| literal_name(element) }
        names.length == elements.length ? names : nil
      end

      def literal_name(node)
        case node
        when Prism::SymbolNode then node.value.to_s
        when Prism::StringNode then node.unescaped
        end
      end
    end
    private_constant :BeforeActionFinder
  end
end

