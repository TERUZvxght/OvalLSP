# frozen_string_literal: true

require "prism"
require_relative "../types"
require_relative "../inference/evaluator"
require_relative "../inference/member_variables"
require_relative "../inference/parameter_types"
require_relative "../inference/services"
require_relative "circle"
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
    # leaned on. Methods that lean on each other are held in a Circle until
    # what they answer agrees, and are cached together.
    class MethodAnalyzer
      DEFAULT_BUDGET = Inference::Trail::MAX_DEPTH
      MAX_STEPS = 30_000
      # Re-evaluating a method for one call's arguments is for small
      # methods close to the one being read.
      MAX_CALL_SITE_DEPTH = 4
      MAX_CALL_SITE_BYTES = 2_000
      # How far to follow a gem: enough for a method that hands on what
      # another one answers, not for a framework's boot.
      LIBRARY_STEPS = 1_500
      MAX_LIBRARY_DEPTH = 12
      # An edit that touches more methods than this is not somebody typing.
      MAX_CHANGED = 8
      MAX_PARSED = 4_096
      METHODS = %i[instance_method singleton_method].freeze
      ATTRIBUTE_READERS = %i[attr_reader attr_accessor].freeze
      ATTRIBUTE_WRITERS = %i[attr_writer attr_accessor].freeze

      def initialize(workspace_index:, method_resolver:, summary_store:, model_registry: nil,
                     generated_method_index: nil, signatures: nil, observation_store: nil, hierarchy_index: nil,
                     generic_rules: nil, guessing: false)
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
        @services = @services.guessing if guessing
        @parsed = {}
      end

      attr_reader :services

      def keep_until_edited(key)
        kept.fetch(key) { kept[key] = yield }
      end

      # `budget:` is how many calls deep to follow. `trail:` is passed by an
      # evaluation already under way, which carries its own.
      def summarize(symbol_id:, budget: DEFAULT_BUDGET, trail: nil)
        cached(symbol_id, trail || own_trail(budget))
      end

      # The type of the value a constant was assigned.
      def summarize_constant(symbol_id:, trail: nil)
        cached(symbol_id, trail || own_trail(DEFAULT_BUDGET))
      end

      # The method evaluated again with one call's argument types in place
      # of its parameters, for a method whose answer depends on them.
      # Answers nil when that is not worth doing.
      def infer_call(symbol_id:, call:, self_type:, trail:, block_type: Types::UNKNOWN)
        return nil unless call.positionals.any? { |type| known?(type) } || call.keywords.any? { |_, type| known?(type) }

        if trail.call_depth >= MAX_CALL_SITE_DEPTH
          trail.clip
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

      # Whether what somebody typing is offered had better rest on how it
      # was before the edit.
      def behind? = @summary_store.behind?

      # Does what was put off for that, before the block.
      def catch_up
        @summary_store.catch_up do
          look_again
          yield
        end
      end

      # Changes when what was found that way is let go of.
      def epoch = @summary_store.epoch

      # Whether a macro -- `attr_accessor` -- made it, rather than a `def`.
      def generates?(symbol_id) = !@generated_method_index&.fact_for(symbol_id).nil?

      private

      def known?(type) = !type.is_a?(Types::Unknown)

      # What reading a method for one call's arguments found, and what it
      # leaned on.
      Reading = Data.define(:type, :dependencies, :assigned_only, :seen, :lowest)

      # Kept until an edit when everything it leaned on is known for good,
      # and for as long as that has not moved otherwise.
      def with_arguments(symbol_id, node, passed, self_type, trail)
        key = [:call, symbol_id, passed, self_type]
        here = [*key, trail.call_depth]
        held = kept[key] || kept[here] || trail.circle.calls[here]&.then { |found| found if trail.circle.current?(found.seen) }
        unless held
          inner = trail.enter_call(symbol_id)
          type = evaluator(symbol_id, inner, self_type: self_type).eval_method(node, parameter_types: passed)
          held = Reading.new(type, inner.dependencies, inner.assigned_only, inner.seen, inner.lowest)
          (held.lowest || trail.budget.provisional? ? trail.circle.calls : kept)[inner.clipped? ? here : key] = held
          trail.circle.calls[here] = held if held.lowest
        end
        held.type
      ensure
        trail.absorb(held.dependencies, held.assigned_only, held.seen, held.lowest) if held
      end

      # What the indexes alone decide, until one of them changes.
      def kept
        now = @services.generation
        held = @kept
        held = @kept = [now, {}] unless held&.first == now
        held.last
      end

      def only(list) = list.length == 1 ? list.first : nil

      def cached(symbol_id, outer)
        look_again if @summary_store.suspended?
        found = @summary_store.fetch(symbol_id)
        return found if found

        circle = outer.circle
        if (held = circle[symbol_id])
          outer.lean_on(symbol_id, held.lowest, held.version)
          return held.summary
        end
        if (at = outer.position_of(symbol_id))
          outer.lean_on(symbol_id, at, 0)
          return pending(symbol_id)
        end
        return found_out(symbol_id, outer) unless library?(symbol_id)
        return widened(symbol_id, :timeout) if outer.library_depth >= MAX_LIBRARY_DEPTH || outer.budget.library.spent?

        found_out(symbol_id, outer)
      end

      # Reads a method nothing is known of yet. Where it is the first of
      # those it leans on, they are all worked out here.
      def found_out(symbol_id, outer)
        return widened(symbol_id, :timeout) if outer.budget.followed.spent?

        if outer.too_deep?
          return widened(symbol_id, :timeout) unless outer.outermost

          outer.circle.leave_out(symbol_id)
          outer.lean_on(symbol_id, outer.outermost, 0)
          return pending(symbol_id)
        end

        circle = outer.circle
        mark = circle.size
        summary, trail = read(symbol_id, outer)
        if trail.lowest.nil? && circle.size == mark
          return summary if summary.status == :timeout && trail.budget.spent?

          return keep(summary, outer)
        end

        circle.hold(summary, lowest: trail.lowest || trail.position, seen: trail.seen)
        settle(symbol_id, mark, outer, summary) unless trail.unfinished?
        held = circle[symbol_id]
        return @summary_store.fetch(symbol_id) || summary.concluded unless held

        circle.level(mark)
        outer.lean_on(symbol_id, held.lowest, held.version)
        held.summary
      end

      # Reads again whatever leaned on an answer that has since changed,
      # until nothing did, and keeps them all.
      def settle(first, mark, outer, summary)
        circle = outer.circle
        at = outer.position + 1
        failed = summary.status == :timeout && outer.budget.followed.spent?
        loop do
          circle.out_of_date(mark).each { |id| read_again(id, circle, outer) unless circle.current?(circle[id].seen) }
          return if circle.since(mark).any? { |id| circle[id].lowest < at }

          take_up_left_out(circle, outer) unless outer.outermost
          # What still waits for nothing but itself never will be known.
          break if circle.out_of_date(mark).empty? && !circle.conclude(mark)
        end
        circle.drop(first) if failed
        circle.release(mark).each { |found| keep(found, outer) }
      end

      # What was too deep to be read where it was met is read from here.
      def take_up_left_out(circle, outer)
        circle.left_out.each do |id|
          circle.take_up(id)
          next if circle[id] || @summary_store.fetch(id) || outer.budget.followed.spent?

          summary, trail = read(id, outer)
          circle.hold(summary, lowest: trail.lowest || trail.position, seen: trail.seen)
        end
      end

      def read_again(symbol_id, circle, outer)
        return circle.give_up_on(symbol_id) if circle[symbol_id].readings >= Circle::READINGS || outer.budget.followed.spent?

        summary, trail = read(symbol_id, outer)
        return circle.give_up_on(symbol_id) if summary.status == :timeout && trail.budget.spent?

        circle.hold(summary, lowest: trail.lowest || trail.position, seen: trail.seen)
      end

      # One reading of its source, and the trail it left.
      # `declarations` stand in for the edited file's own.
      def read(symbol_id, outer, declarations: nil)
        return read_library(symbol_id, outer) if library?(symbol_id)

        trail = outer.enter(symbol_id)
        [evaluated(symbol_id, trail, declarations || @workspace_index.declarations_with_uri(symbol_id)), trail]
      rescue Inference::BudgetExceeded
        [widened(symbol_id, :timeout), trail]
      end

      # A gem's method is read within its own allowance, and whatever that
      # finds is the answer until the gems change: nothing somebody types in
      # the workspace makes it worth asking again.
      def read_library(symbol_id, outer)
        trail = outer.enter_library(symbol_id, steps: LIBRARY_STEPS)
        summary = begin
          evaluated(symbol_id, trail, @workspace_index.declarations_with_uri(symbol_id))
        rescue Inference::BudgetExceeded
          widened(symbol_id, :complete)
        end
        outer.budget.library.give_back(trail.budget.remaining) if trail.budget.remaining.positive?
        [summary.with(status: :complete, dependencies: [], assigned_only: []), trail]
      end

      def evaluated(symbol_id, trail, declarations)
        METHODS.include?(symbol_id.kind) ? summarize_method(symbol_id, trail, declarations) : summarize_value(symbol_id, trail, declarations)
      end

      def keep(summary, outer)
        concluded = summary.concluded
        return @summary_store.replace_for_now(concluded) if outer.budget.provisional?

        @summary_store.replace(concluded, lasting: library?(summary.symbol_id))
        concluded
      end

      def own_trail(depth)
        Inference::Trail.new(budget: Inference::Budget.new(MAX_STEPS), max_depth: depth)
      end

      # After an edit: reads the methods it changed, with everybody else
      # answering what they did. What comes out the same leaves those that
      # lean on it as they were.
      def look_again
        suspended = @summary_store.take_suspended
        return if suspended.nil?

        put_back(suspended)
      rescue Interrupted
        @summary_store.suspend_again(suspended)
        raise
      end

      def put_back(suspended)
        return if suspended.changed == :everything

        methods = suspended.changed.grep(Index::SymbolId)
        return if methods.length > MAX_CHANGED

        former = suspended.summaries
        dependents = dependents_in(former)
        met = []
        again = methods.to_h { |id| [id, read_beside(id, former, met, dependents, suspended.before[id])] }
        moved = everything_from(suspended.changed.flat_map { |id| waiting_for(id, former[id], again[id], dependents[id]) }, dependents)
        former.each { |id, summary| @summary_store.replace(summary) unless moved.include?(id) || again.key?(id) }
        changed = again.reject { |id, summary| summary && former[id]&.same_answer?(summary) }
        [*again.values.compact, *met].each do |summary|
          stands = summary.dependencies.none? { |id| moved.include?(id) || changed.key?(id) }
          @summary_store.replace(summary) if stands && !moved.include?(summary.symbol_id)
        end
      end

      def dependents_in(summaries)
        summaries.each_value.with_object(Hash.new { |all, id| all[id] = [] }) do |summary, dependents|
          summary.dependencies.each { |id| dependents[id] << summary }
        end
      end

      def everything_from(summaries, dependents)
        queue = summaries.dup
        found = Set.new
        until queue.empty?
          id = queue.shift.symbol_id
          queue.concat(dependents[id]) if found.add?(id)
        end
        found
      end

      # nil where it could not be read, or where what it says may be only
      # what it said. `met` gathers methods nothing was known of before.
      def read_beside(symbol_id, former, met, dependents, declared_before)
        trail = own_trail(DEFAULT_BUDGET)
        circle = trail.circle
        former.each_value { |summary| circle.hold(summary, lowest: 0, fixed: true) }
        mark = circle.size
        summary, reading = read(symbol_id, trail)
        return nil if summary.status == :timeout || circle.left_out.any? || circle.out_of_date(mark).any?

        circular = everything_from(dependents[symbol_id], dependents)
        circular << symbol_id if reading.seen.key?(symbol_id)
        return nil unless circular.empty? || rests_on_the_same?(symbol_id, former, circular, summary, declared_before)

        met.concat(circle.release(mark).map(&:concluded))
        summary.concluded
      end

      # Those that asked a changed method for something it no longer says.
      def waiting_for(symbol_id, was, now, dependents)
        return dependents unless was && now && Types.all_identical?(was.variable_writes, now.variable_writes)
        return [] if was.same_return?(now) && !answers_by_argument?(symbol_id, now)

        dependents.reject { |summary| summary.assigned_only.include?(symbol_id) }
      end

      # Whether those that call it had it read for the arguments they pass
      # (`#infer_call`), so that what it answers by itself is not all they
      # know of it.
      def answers_by_argument?(symbol_id, summary)
        return false unless Types.uncertain?(summary.return_type)

        @workspace_index.declarations_with_uri(symbol_id).any? do |uri, declaration|
          method_node(declaration, @workspace_index.body_source(uri, declaration))&.parameters
        end
      end

      # `@size = 1` edited to `@size = grown`, where `grown` answers `@size`:
      # it comes out an Integer still, and only because it was one. So what
      # the method says without those that lean on it has to be the same too,
      # and it has to ask at least those of them it asked before.
      def rests_on_the_same?(symbol_id, former, circular, now, declared_before)
        return false if declared_before.nil? || former[symbol_id].nil?
        return false if ((former[symbol_id].dependencies.to_set & circular) - now.dependencies).any?

        uri, own = declared_before
        now_declared = @workspace_index.declarations_with_uri(symbol_id)
        then_declared = now_declared.reject { |other, _| other == uri } + own.map { |declaration| [uri, declaration] }
        before, after = [then_declared, now_declared].map { |declarations| read_without(symbol_id, former, circular, declarations) }
        before.same_answer?(after)
      end

      def read_without(symbol_id, former, circular, declarations)
        trail = own_trail(DEFAULT_BUDGET)
        [*circular, symbol_id].each { |id| trail.circle.hold(pending(id), lowest: 0, fixed: true) }
        former.each { |id, summary| trail.circle.hold(summary, lowest: 0, fixed: true) unless trail.circle[id] }
        read(symbol_id, trail, declarations: declarations).first
      end

      def library?(symbol_id)
        uri, = @workspace_index.declarations_with_uri(symbol_id).first
        !uri.nil? && @workspace_index.library?(uri)
      end

      def widened(symbol_id, status)
        MethodSummary.new(symbol_id: symbol_id, return_type: Types::UNKNOWN, dependencies: [], confidence: :low,
                          generation: @summary_store.generation, status: status)
      end

      # What a method answers those it is itself waiting for.
      def pending(symbol_id)
        MethodSummary.new(symbol_id: symbol_id, return_type: Types::PENDING, dependencies: [], confidence: :low,
                          generation: @summary_store.generation, status: :complete,
                          variable_writes: Hash.new(Types::PENDING).freeze)
      end

      def summarize_method(symbol_id, trail, declarations)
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
        type = Types.readable(Types.join(types))
        MethodSummary.new(
          symbol_id: symbol_id, answer: type, return_type: Types.substitute(type, {}), dependencies: trail.dependencies.to_a - [symbol_id],
          assigned_only: trail.assigned_only.to_a - [symbol_id],
          confidence: certain && !Types.uncertain?(type) && trail.status == :complete ? :high : :low,
          generation: @summary_store.generation, status: trail.status,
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
              .transform_values { |writes| Types.readable(Types.join(writes.flat_map(&:last))) }
      end

      def summarize_value(symbol_id, trail, declarations)
        _uri, declaration = declarations.first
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
