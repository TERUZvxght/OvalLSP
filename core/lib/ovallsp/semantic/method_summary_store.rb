# frozen_string_literal: true

require "set"

module Ovallsp
  module Semantic
    # A cached summary of one method's inferred return type.
    #
    # - return_type: the inferred return type (implicit last expression,
    #   unioned with every explicit `return`'s value across every reachable
    #   exit path).
    # - dependencies: SymbolIds of every method this summary's computation
    #   called into to determine the return type — what
    #   MethodSummaryStore#invalidate walks to find dependents.
    # - confidence: :high (the return type came from direct, unambiguous
    #   evidence) or :low (some part of the computation degraded — an
    #   unresolved call, a widened recursion, multiple differently-shaped
    #   declarations for the same symbol with no RBS to disambiguate, ...).
    # - generation: MethodSummaryStore#generation at the moment this
    #   summary was computed and stored.
    # - status: :complete, :partial (some declarations couldn't be
    #   analyzed at all), :timeout (the analysis budget ran out), or
    #   :recursive_widened (direct or mutual recursion was cut off).
    # `parameter_types` and `effects` were removed in 0.2.16. Both were
    # written on every summary -- `{}` and `[]` at one site, a built Hash
    # at the other -- and read by nothing: instrumenting the accessors
    # and grepping both trees found writers only. A field nobody reads
    # is a field the next reader has to work out the meaning of before
    # discovering it has none (`048`).
    #
    # - yields: the types the method passes to its block, by position.
    # - variable_writes: name => type, for every instance or class variable
    #   the method assigns.
    # - assigned_only: which of the dependencies it asked for nothing but
    #   what they assign.
    # - answer: the return type with Types::BLOCK_RESULT still standing
    #   where the method hands back what its block said.
    MethodSummary = Data.define(:symbol_id, :return_type, :dependencies, :confidence, :generation, :status,
                                :yields, :variable_writes, :answer, :assigned_only) do
      def initialize(return_type:, yields: [].freeze, variable_writes: {}.freeze, answer: return_type,
                     assigned_only: [].freeze, **rest)
        super
      end

      def same_answer?(other) = same_return?(other) && Types.all_identical?(variable_writes, other.variable_writes)

      def same_return?(other)
        Types.identical?(answer, other.answer) && Types.identical?(return_type, other.return_type) &&
          Types.all_identical?(yields, other.yields)
      end

      # Whether there is nothing in it left to guess.
      def certain? = confidence == :high && variable_writes.each_value.none? { |type| Types.uncertain?(type) }

      # The answer with nothing in it still being found out.
      def concluded = changed { |type| Types.concluded(type) }

      def bounded = changed { |type| Types.bounded(type) }

      # The answer as part of what it is.
      def widened = changed { |type| Types.normalize_union([type, Types::UNKNOWN]) }

      private

      def changed(&)
        with(answer: yield(answer), return_type: yield(return_type), yields: yields.map(&),
             variable_writes: variable_writes.transform_values(&))
      end

      public

      # The return type of one call, whose block answered `block_type`, on
      # the receiver `bindings` says what `self` and `instance` are for.
      def return_type_with(block_type, bindings = {})
        Types.substitute(answer, bindings.merge(Types::BLOCK_RESULT.name => block_type))
      end
    end

    # Caches MethodSummary by SymbolId and tracks a reverse dependency
    # graph (who calls whom) so invalidating one method's summary also
    # invalidates every summary that was computed *using* it — the same
    # generation-bumping, mutex-guarded aggregation pattern WorkspaceIndex/
    # Semantic::HierarchyIndex already use
    # (docs/design/tasks/010-method-summaries-and-call-chains.md).
    class MethodSummaryStore
      def initialize(origin: nil)
        @mutex = Mutex.new
        @summaries = {}
        # Reverse edges: dependency SymbolId -> Set of SymbolIds whose last
        # computed summary depended on it. Forward edges (a summary's own
        # `dependencies`) live on the MethodSummary itself; this is only
        # ever used to walk "what needs to be invalidated".
        @dependents = Hash.new { |h, k| h[k] = Set.new }
        @generation = 0
        @lasting = Set.new
        @suspended = nil
        @twin = nil
        @origin = origin
        @passing = Set.new
        @epoch = 0
        @catching_up = false
      end

      # Another store that forgets whatever this one does, when it does. What
      # it holds is for offering only, so while either is behind it goes on
      # with what was known before.
      def twin = @twin ||= self.class.new(origin: self)

      # Whether an edit took out what has not been looked at again. How long
      # that takes is not to be seen from how much it is, so nothing that is
      # wanted between two keystrokes waits for it.
      def behind? = !@catching_up && (!@suspended.nil? || !!@origin&.behind?)

      # Works out in the block what was put off, and has it put off still
      # where that is interrupted.
      def catch_up
        put_off = @suspended
        @catching_up = true
        let_go if @origin
        yield
      rescue Interrupted
        suspend_again(put_off) if put_off
        raise
      ensure
        @catching_up = false
      end

      # Changes whenever a twin lets go of what it found while the other was
      # behind.
      attr_reader :epoch

      def generation
        @mutex.synchronize { @generation }
      end

      def fetch(symbol_id)
        found = @mutex.synchronize { @summaries[symbol_id] }
        return found if found || @origin.nil?

        own = former(symbol_id) if behind?
        return own if own

        # What the other does not know is what this one is there to guess.
        known = behind? ? @origin.former(symbol_id) : @origin.fetch(symbol_id)
        known if known&.certain?
      end

      # What it answers, or did until an edit took that out.
      def former(symbol_id)
        @mutex.synchronize { @summaries[symbol_id] || @suspended&.summaries&.fetch(symbol_id, nil) }
      end

      # Installs `summary`, replacing any prior summary (and its reverse
      # dependency edges) for the same symbol_id.
      # `lasting` is a summary no edit to the workspace changes: a gem's.
      def replace(summary, lasting: false)
        @mutex.synchronize do
          lasting ? @lasting << summary.symbol_id : @lasting.delete(summary.symbol_id)
          remove_edges_locked(summary.symbol_id)
          summary.dependencies.each { |dep| @dependents[dep] << summary.symbol_id }
          @summaries[summary.symbol_id] = summary
          @origin && behind? ? @passing << summary.symbol_id : @passing.delete(summary.symbol_id)
          @generation += 1
        end
      end

      # An answer found in a hurry. A twin may go by it until there has been
      # time for a better one; whoever else asks has to find out.
      def replace_for_now(summary)
        return summary if @origin.nil? || summary.return_type.is_a?(Types::Unknown)

        replace(summary)
        @mutex.synchronize { @passing << summary.symbol_id }
        summary
      end

      # Removes the cached summary for every id in `symbol_ids`, and
      # transitively for everything that (directly or indirectly)
      # depended on any of them — `A#foo` calling `B#bar` means a change
      # to `B#bar` must invalidate `A#foo` too, however many calls deep.
      # Returns the full set actually removed (useful for logging/tests;
      # includes ids that were never cached, harmlessly).
      #
      # `before` is how each of them was declared until now, as
      # `[uri, declarations]` of the file that was edited.
      def invalidate(symbol_ids, before: {})
        @twin&.invalidate(symbol_ids, before: before)
        @mutex.synchronize do
          to_remove = Set.new
          queue = Array(symbol_ids).dup
          until queue.empty?
            id = queue.shift
            next if to_remove.include?(id)

            to_remove << id
            queue.concat(@dependents.fetch(id, []).to_a)
          end

          # Only actually-cached ids count toward "something changed" —
          # #invalidate is routinely called with symbol_ids that were
          # never summarized in the first place (e.g. Server invalidating
          # every method whose file changed, most of which nothing ever
          # queried yet), and that must stay a true no-op rather than
          # bumping generation for nothing.
          actually_cached = to_remove.select { |id| @summaries.key?(id) }
          suspend_locked(Array(symbol_ids), before, actually_cached.to_h { |id| [id, @summaries[id]] })
          actually_cached.each { |id| remove_edges_locked(id); @summaries.delete(id) }
          @generation += 1 unless actually_cached.empty?
          to_remove
        end
      end

      # Model/schema refreshes can change the meaning of generated
      # delegate methods without changing any source declaration. Clear
      # the cache as one generation change so those summaries are lazily
      # recomputed against the new ModelRegistry.
      def clear
        @twin&.clear
        @mutex.synchronize do
          @suspended = nil
          @passing.clear
          return if @summaries.empty?

          @summaries.clear
          @lasting.clear
          @dependents.clear
          @generation += 1
        end
      end

      # What an edit took out, and which of it was edited, with how it was
      # written before: most edits to a method change nothing for those that
      # call it, and then what they were found to answer still stands. After
      # a change to `:everything` none of it does.
      Suspended = Data.define(:changed, :before, :summaries)

      def suspended? = !@suspended.nil? && (@origin.nil? || @catching_up)

      # Hands it over; whoever takes it puts back what still holds.
      def take_suspended
        @mutex.synchronize do
          taken = @suspended
          @suspended = nil
          taken
        end.tap { @twin&.let_go }
      end

      # For one that could not finish with it.
      def suspend_again(taken)
        @mutex.synchronize { suspend_locked(taken.changed, taken.before, taken.summaries) }
      end

      # Lets go of what rested on how things were.
      def let_go
        @mutex.synchronize do
          forget_passing_locked
          @epoch += 1
          @generation += 1
        end
      end

      # Everything but what the installed gems' methods answer.
      def clear_workspace
        @twin&.clear_workspace
        @mutex.synchronize do
          forget_passing_locked
          gone = @summaries.reject { |id, _| @lasting.include?(id) }
          suspend_locked(:everything, {}, gone)
          next if gone.empty?

          gone.each_key { |id| @summaries.delete(id) }
          @dependents.clear
          @generation += 1
        end
      end

      private

      def forget_passing_locked
        @passing.each { |id| remove_edges_locked(id); @summaries.delete(id) }
        @passing.clear
      end

      def suspend_locked(changed, before, summaries)
        return if summaries.empty? && @suspended.nil?

        everything = [changed, @suspended&.changed].include?(:everything)
        @suspended = Suspended.new(changed: everything ? :everything : Array(@suspended&.changed) | changed,
                                   before: before.merge(@suspended&.before.to_h),
                                   summaries: summaries.merge(@suspended&.summaries.to_h))
      end

      def remove_edges_locked(symbol_id)
        summary = @summaries[symbol_id]
        return unless summary

        summary.dependencies.each { |dep| @dependents[dep]&.delete(symbol_id) }
      end
    end
  end
end
