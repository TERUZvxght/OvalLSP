# frozen_string_literal: true

require "prism"
require_relative "../types"
require_relative "../inference/evaluator"
require_relative "../inference/member_variables"
require_relative "../inference/parameter_types"
require_relative "../inference/services"
require_relative "method_summary_store"
require_relative "receiver_resolution"

module Ovallsp
  module Semantic
    # What a method answers, read from its body: its return type, what it
    # yields, and what it assigns to its object's variables. The body is
    # evaluated by the same Inference::Evaluator the document being edited
    # is, so a call chain through six files is one question asked six times
    # rather than two engines that have to agree.
    #
    # Summaries are cached in MethodSummaryStore with the methods they
    # leaned on. Recursion and depth are cut off by Inference::Trail; an
    # answer that was cut short says so in its `status` and is not cached,
    # because asked on its own it may have a better one.
    class MethodAnalyzer
      DEFAULT_BUDGET = Inference::Trail::MAX_DEPTH
      MAX_STEPS = 30_000
      # Re-evaluating a method for one call's arguments is for small
      # methods close to the question.
      MAX_CALL_SITE_DEPTH = 4
      MAX_CALL_SITE_BYTES = 2_000
      # How far to follow a gem: enough for a method that hands on what
      # another one answers, not for a framework's boot.
      LIBRARY_STEPS = 1_500
      LIBRARY_DEPTH = 3
      MAX_LIBRARY_DEPTH = Inference::Trail::MAX_DEPTH
      MAX_PARSED = 4_096
      ATTRIBUTE_READERS = %i[attr_reader attr_accessor].freeze
      ATTRIBUTE_WRITERS = %i[attr_writer attr_accessor].freeze

      def initialize(workspace_index:, method_resolver:, summary_store:, model_registry: nil,
                     generated_method_index: nil, signatures: nil, observation_store: nil, hierarchy_index: nil,
                     generic_rules: nil)
        @workspace_index = workspace_index
        @summary_store = summary_store
        @generated_method_index = generated_method_index
        @services = Inference::Services.new(
          model_registry: model_registry || Models::ModelRegistry.new,
          generic_rules: generic_rules || BuiltInGenericRules.registry,
          method_resolver: method_resolver, method_analyzer: self, signatures: signatures,
          observation_store: observation_store, workspace_index: workspace_index,
          hierarchy_index: hierarchy_index || method_resolver.hierarchy_index
        )
        @parsed = {}
      end

      attr_reader :services

      def keep_until_edited(key)
        kept.fetch(key) { kept[key] = yield }
      end

      # `budget:` is how many calls deep to follow. `trail:` is passed by an
      # evaluation already under way, which carries its own.
      def summarize(symbol_id:, budget: DEFAULT_BUDGET, trail: nil)
        cached(symbol_id, budget, trail) { |inner| summarize_method(symbol_id, inner) }
      end

      # The type of the value a constant was assigned.
      def summarize_constant(symbol_id:, trail: nil)
        cached(symbol_id, DEFAULT_BUDGET, trail) { |inner| summarize_value(symbol_id, inner) }
      end

      # The method evaluated again with one call's argument types in place
      # of its parameters, for a method whose answer depends on them.
      # Answers nil when that is not worth doing.
      def infer_call(symbol_id:, call:, self_type:, trail:, block_type: Types::UNKNOWN)
        return nil unless call.positionals.any? { |type| known?(type) } || call.keywords.any? { |_, type| known?(type) }

        if trail.depth >= MAX_CALL_SITE_DEPTH || trail.visiting?(symbol_id) || trail.too_deep?
          trail.unsettle
          return nil
        end

        uri, declaration = only(@workspace_index.declarations_with_uri(symbol_id))
        body = declaration && @workspace_index.body_source(uri, declaration)
        return nil unless body && body.bytesize <= MAX_CALL_SITE_BYTES

        node = method_node(declaration, body)
        passed = node && Inference::ParameterTypes.passed(node.parameters, call)
        return nil if passed.nil? || passed.empty?

        type = with_arguments(symbol_id, node, passed, self_type, trail)
        Types.substitute(type, Types::BLOCK_RESULT.name => block_type)
      rescue Inference::BudgetExceeded
        nil
      end

      private

      def known?(type) = !type.is_a?(Types::Unknown)

      # Kept when nothing about where it was asked from decided it.
      def with_arguments(symbol_id, node, passed, self_type, trail)
        key = [:call, symbol_id, passed, self_type]
        type, dependencies = kept[key]
        trail.dependencies.merge(dependencies) if type
        return type if type

        inner = trail.enter(symbol_id)
        type = evaluator(symbol_id, inner, self_type: self_type).eval_method(node, parameter_types: passed)
        kept[key] = [type, inner.dependencies] unless inner.unsettled?
        type
      ensure
        trail.dependencies.merge(inner.dependencies) if inner
        trail.unsettle if inner&.unsettled?
      end

      # What the indexes alone decide, until one of them changes.
      def kept
        now = @services.generation
        held = @kept
        held = @kept = [now, {}] unless held&.first == now
        held.last
      end

      def only(list) = list.length == 1 ? list.first : nil

      def cached(symbol_id, budget, trail)
        found = @summary_store.fetch(symbol_id)
        return found if found

        partial = @summary_store.tentative(symbol_id)
        library = library?(symbol_id)
        return partial if partial && (library || trail&.alone)
        return cached_library_method(symbol_id, trail) { |inner| yield inner } if library

        outer = trail || own_trail(budget)
        return partial || widened(symbol_id, :recursive_widened) if outer.visiting?(symbol_id)
        return partial || widened(symbol_id, :timeout) if outer.too_deep?

        # Cut short every time it was reached from another method: asked on
        # its own, it gets the best answer there is, and keeps it.
        outer = own_trail(budget, alone: true) if partial
        inner = outer.enter(symbol_id)
        summary = yield inner
        if summary.settled || outer.depth.zero?
          @summary_store.replace(summary = summary.with(settled: true))
        else
          @summary_store.offer(summary)
        end
        summary
      rescue Inference::BudgetExceeded
        widened(symbol_id, :timeout).with(dependencies: inner.dependencies.to_a - [symbol_id])
      end

      def own_trail(depth, alone: false)
        Inference::Trail.new(budget: Inference::Budget.new(MAX_STEPS), max_depth: depth, alone: alone)
      end

      # A gem's method is read once, within its own allowance, and whatever
      # that finds is the answer until the gems change: nothing somebody
      # types in the workspace makes it worth asking again.
      def cached_library_method(symbol_id, trail)
        outer = trail || Inference::Trail.new(budget: Inference::Budget.new(MAX_STEPS))
        return widened(symbol_id, :recursive_widened) if outer.visiting?(symbol_id)
        return widened(symbol_id, :timeout) if outer.depth >= MAX_LIBRARY_DEPTH || outer.budget.library.spent?

        inner = outer.enter_library(symbol_id, steps: LIBRARY_STEPS, depth: LIBRARY_DEPTH)
        summary = begin
          yield inner
        rescue Inference::BudgetExceeded
          widened(symbol_id, :complete)
        end
        outer.budget.library.give_back(inner.budget.remaining) if inner.budget.remaining.positive?
        summary = summary.with(status: :complete, dependencies: [], settled: true)
        if inner.status == :recursive_widened
          @summary_store.offer(summary)
        else
          @summary_store.replace(summary, lasting: true)
        end
        summary
      end

      def library?(symbol_id)
        uri, = @workspace_index.declarations_with_uri(symbol_id).first
        !uri.nil? && @workspace_index.library?(uri)
      end

      def widened(symbol_id, status)
        MethodSummary.new(symbol_id: symbol_id, return_type: Types::UNKNOWN, dependencies: [], confidence: :low,
                          generation: @summary_store.generation, status: status, settled: false)
      end

      def summarize_method(symbol_id, trail)
        declarations = @workspace_index.declarations_with_uri(symbol_id)
        generated = @generated_method_index&.fact_for(symbol_id)
        return summary_of(symbol_id, trail, [generated_type(generated, trail)], certain: true) if generated
        return widened(symbol_id, :partial) if declarations.empty?

        frames = []
        types = declarations.map do |uri, declaration|
          node = method_node(declaration, @workspace_index.body_source(uri, declaration))
          next Types::UNKNOWN unless node

          evaluator = evaluator(symbol_id, trail)
          frames << evaluator.frame
          declared = Inference::ParameterTypes.declared(@services.signatures, symbol_id, node.parameters)
          evaluator.eval_method(node, parameter_types: declared)
        end
        summary_of(symbol_id, trail, types, certain: declarations.length == 1 && frames.length == 1, frames: frames)
      end

      def summary_of(symbol_id, trail, types, certain:, frames: [])
        type = Types.join(types)
        MethodSummary.new(
          symbol_id: symbol_id, answer: type, return_type: Types.substitute(type, {}), dependencies: trail.dependencies.to_a - [symbol_id],
          confidence: certain && !Types.uncertain?(type) && trail.status == :complete ? :high : :low,
          generation: @summary_store.generation, status: trail.status, settled: !trail.unsettled?,
          yields: yielded(frames), variable_writes: written(frames)
        )
      end

      # One list of types per position, over every `yield` in the method.
      def yielded(frames)
        calls = frames.flat_map(&:yields)
        width = calls.map(&:length).max || 0
        Array.new(width) { |index| Types.join(calls.map { |types| types[index] || Types::NIL }) }
      end

      def written(frames)
        frames.flat_map { |frame| frame.variable_writes.to_a }
              .group_by(&:first)
              .transform_values { |writes| Types.join(writes.flat_map(&:last)) }
      end

      def summarize_value(symbol_id, trail)
        _uri, declaration = @workspace_index.declarations_with_uri(symbol_id).first
        source = declaration&.body_source
        return widened(symbol_id, :partial) if source.nil? || source.empty?

        parsed = Prism.parse(source)
        return widened(symbol_id, :partial) unless parsed.success?

        owner = symbol_id.owner && Index::SymbolId.bare_name(symbol_id.owner)
        self_type = owner && Types.class_object(Types::Nominal.new(name: owner, rooted: true))
        frame = Inference::Frame.new(self_type: self_type, nesting: nesting_of(owner), owner: owner)
        type = Inference::Evaluator.new(services: @services, trail: trail, frame: frame).eval_node(parsed.value, {})
        summary_of(symbol_id, trail, [type], certain: true)
      end

      def evaluator(symbol_id, trail, self_type: nil)
        owner = ReceiverResolution.canonical_receiver_name(symbol_id.owner)
        singleton = symbol_id.kind == :singleton_method
        nominal = Types::Nominal.new(name: owner, rooted: !symbol_id.owner.nil?)
        frame = Inference::Frame.new(
          self_type: self_type || (singleton ? Types.class_object(nominal) : nominal),
          nesting: nesting_of(owner), method_name: symbol_id.name.to_sym, owner: owner,
          variables: Inference::MemberVariables.new(services: @services, trail: trail).scope(owner, singleton: singleton)
        )
        Inference::Evaluator.new(services: @services, trail: trail, frame: frame)
      end

      # A declaration records its owner rather than the `class` lines around
      # it, so every enclosing namespace is taken to have been opened.
      def nesting_of(owner)
        return [] if owner.nil? || owner.empty?

        parts = owner.split("::")
        parts.length.downto(1).map { |length| parts.first(length).join("::") }
      end

      # A body is kept without its `def`, and `yield` or a parameter's name
      # mean nothing outside one, so it is put back into one to be parsed.
      def method_node(declaration, body)
        return nil unless body

        source = "def method_body(#{declaration.parameters.map(&:label).join(', ')})\n#{body}\nend"
        @parsed.fetch(source) do
          @parsed.clear if @parsed.size >= MAX_PARSED
          result = Prism.parse(source)
          node = result.value.statements.body.first
          @parsed[source] = result.success? && node.is_a?(Prism::DefNode) ? node : nil
        end
      end

      # --- methods with no body of their own ---------------------------

      def generated_type(fact, trail)
        case fact.origin
        when :delegate then delegated_type(fact, trail)
        when *ATTRIBUTE_READERS, *ATTRIBUTE_WRITERS then attribute_type(fact, trail)
        else fact.metadata[:default] ? defaulted_type(fact, trail) : fact.return_type || Types::UNKNOWN
        end
      end

      # `class_attribute :formats, default: []` starts as that, and anybody
      # may assign it something else.
      def defaulted_type(fact, trail)
        return fact.return_type || Types::UNKNOWN if fact.name.end_with?("?")

        parsed = Prism.parse(fact.metadata[:default])
        return Types::UNKNOWN unless parsed.success?

        owner = Index::SymbolId.bare_name(fact.owner)
        frame = Inference::Frame.new(self_type: Types.class_object(Types::Nominal.new(name: owner, rooted: true)),
                                     nesting: nesting_of(owner), owner: owner)
        default = Inference::Evaluator.new(services: @services, trail: trail, frame: frame).eval_node(parsed.value, {})
        default == Types::NIL ? Types::UNKNOWN : Types.normalize_union([Types.generalized(default), Types::UNKNOWN])
      end

      def attribute_type(fact, trail)
        owner = Index::SymbolId.bare_name(fact.owner)
        members = Inference::MemberVariables.new(services: @services, trail: trail)
        members.scope(owner, singleton: fact.kind == :singleton_method)
               .type_of(:"@#{fact.name.delete_suffix('=')}") || Types::UNKNOWN
      end

      # `delegate :name, to: :company` is `company.name`.
      def delegated_type(fact, trail)
        target = fact.metadata[:to].to_s
        name = fact.metadata[:delegated_name]
        return Types::UNKNOWN if target.empty? || name.nil?

        calls = Inference::CallResolver.new(services: @services, trail: trail)
        owner = Types::Nominal.new(name: Index::SymbolId.bare_name(fact.owner), rooted: true)
        receiver = calls.resolve(owner, Inference::Call.simple(target))
        type = calls.resolve(Types.remove_nil(receiver), Inference::Call.simple(name))
        return Types::UNKNOWN if type.is_a?(Types::Unknown)

        fact.metadata[:allow_nil] ? Types.normalize_union([type, Types::NIL]) : type
      end
    end
  end
end
