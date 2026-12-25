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
    # - answer: the return type with Types::BLOCK_RESULT still standing
    #   where the method hands back what its block said.
    MethodSummary = Data.define(:symbol_id, :return_type, :dependencies, :confidence, :generation, :status,
                                :yields, :variable_writes, :answer, :settled) do
      def initialize(return_type:, yields: [].freeze, variable_writes: {}.freeze, answer: return_type, settled: true, **rest)
        super
      end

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
      def initialize
        @mutex = Mutex.new
        @summaries = {}
        # Reverse edges: dependency SymbolId -> Set of SymbolIds whose last
        # computed summary depended on it. Forward edges (a summary's own
        # `dependencies`) live on the MethodSummary itself; this is only
        # ever used to walk "what needs to be invalidated".
        @dependents = Hash.new { |h, k| h[k] = Set.new }
        @generation = 0
        @lasting = Set.new
        @tentative = {}
      end

      def generation
        @mutex.synchronize { @generation }
      end

      def fetch(symbol_id)
        @mutex.synchronize { @summaries[symbol_id] }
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
          @generation += 1
        end
      end

      # Removes the cached summary for every id in `symbol_ids`, and
      # transitively for everything that (directly or indirectly)
      # depended on any of them — `A#foo` calling `B#bar` means a change
      # to `B#bar` must invalidate `A#foo` too, however many calls deep.
      # Returns the full set actually removed (useful for logging/tests;
      # includes ids that were never cached, harmlessly).
      def invalidate(symbol_ids)
        @mutex.synchronize do
          @tentative.clear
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
        @mutex.synchronize do
          return if @summaries.empty? && @tentative.empty?

          @summaries.clear
          @lasting.clear
          @tentative.clear
          @dependents.clear
          @generation += 1
        end
      end

      # An answer cut short by its own recursion. Asked again it is likely
      # to be cut short the same way, and a class whose methods all lean on
      # one another asks thousands of times, so the third is kept.
      ATTEMPTS = 3

      def offer(summary)
        @mutex.synchronize do
          attempts, = @tentative[summary.symbol_id]
          @tentative[summary.symbol_id] = [attempts.to_i + 1, summary]
        end
      end

      def tentative(symbol_id)
        attempts, summary = @mutex.synchronize { @tentative[symbol_id] }
        summary if attempts && attempts >= ATTEMPTS
      end

      # Everything but what the installed gems' methods answer.
      def clear_workspace
        @mutex.synchronize do
          @tentative.clear
          gone = @summaries.keys.reject { |id| @lasting.include?(id) }
          next if gone.empty?

          gone.each { |id| @summaries.delete(id) }
          @dependents.clear
          @generation += 1
        end
      end

      private

      def remove_edges_locked(symbol_id)
        summary = @summaries[symbol_id]
        return unless summary

        summary.dependencies.each { |dep| @dependents[dep]&.delete(symbol_id) }
      end
    end
  end
end
