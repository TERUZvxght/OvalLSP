# frozen_string_literal: true

require_relative "../index/reference"

module Ovallsp
  module Semantic
    # Aggregates resolved Index::Reference values across every indexed
    # file, keyed by SymbolId — the same role WorkspaceIndex plays for
    # declarations, HierarchyIndex for ancestor facts
    # (docs/design/tasks/014-reference-index-and-find-references.md
    # required interface). Deliberately holds only already-*resolved*
    # References (Semantic::ReferenceResolver's output), never raw
    # Index::ReferenceCandidate values -- resolution needs the whole
    # workspace's declarations, which this class has no reason to know
    # about itself.
    #
    # Mutation is single-writer, mutex-guarded, generation-bumping --
    # the same aggregation pattern WorkspaceIndex/HierarchyIndex/
    # Signatures::Environment already use throughout this codebase.
    #
    # `on_demand` is called with the kind and name of what is asked about
    # before it is answered, and may add what it finds.
    class ReferenceIndex
      # A name as any of its spellings has it: `Shop::Item` as `Item`,
      # `total=` as `total`.
      def self.word(name) = name.to_s.split("::").last.to_s.delete_suffix("=")

      def initialize(on_demand: ->(_kind, _name) {})
        @on_demand = on_demand
        @mutex = Mutex.new
        @by_uri = {}
        @by_symbol = Hash.new { |h, k| h[k] = [] }
        @generation = 0
      end

      def generation
        @mutex.synchronize { @generation }
      end

      # Full swap of `uri`'s contribution -- a reference that disappeared
      # in a new version of the file (code deleted, a call rewritten)
      # doesn't linger, matching every other per-file index's replace
      # contract in this codebase.
      def replace_file(uri:, references:)
        @mutex.synchronize do
          remove_file_locked(uri)
          @by_uri[uri] = references
          references.each { |reference| @by_symbol[reference.symbol_id] << [uri, reference] }
          @generation += 1
        end
      end

      def add(uri:, references:)
        @mutex.synchronize do
          known = (@by_uri[uri] ||= [])
          fresh = references.uniq - known
          known.concat(fresh)
          fresh.each { |reference| @by_symbol[reference.symbol_id] << [uri, reference] }
          @generation += 1 unless fresh.empty?
        end
      end

      def clear
        @mutex.synchronize do
          @by_uri.clear
          @by_symbol.clear
        end
      end

      def remove_file(uri)
        @mutex.synchronize do
          removed = remove_file_locked(uri)
          @generation += 1 if removed
          removed
        end
      end

      # Every Reference resolved to `symbol_id` whose confidence meets
      # `minimum_confidence:` (`:low` accepts both `:low` and `:high`;
      # `:high` accepts only `:high`) -- "ambiguous callを確定参照として
      # 扱わない" is enforced here, at query time, not by dropping
      # low-confidence references at resolve time (a caller building a
      # Rename preview, unlike plain Find References, may want to see them).
      # `limit:` truncates for a large result set ("大量結果でpartial...が
      # 機能する").
      def references(symbol_id, minimum_confidence: :high, limit: nil)
        @on_demand.call(symbol_id.kind, symbol_id.name)
        @mutex.synchronize do
          matches = @by_symbol.fetch(symbol_id, []).filter_map { |(_uri, r)| r if meets?(r.confidence, minimum_confidence) }
          limit ? matches.first(limit) : matches
        end
      end

      # Every symbol of this kind and name something refers to.
      def symbols(kind:, name:)
        @on_demand.call(kind, name)
        @mutex.synchronize { @by_symbol.keys.select { |found| found.kind == kind && found.name == name } }
      end

      # The certain references written as these candidates are, and maybe
      # others, in one file.
      def references_in(uri, candidates)
        candidates.map { |found| [found.kind, found.name] }.uniq.each { |kind, name| @on_demand.call(kind, name) }
        @mutex.synchronize { @by_uri.fetch(uri, []).select { |found| found.confidence == :high } }
      end

      private

      def meets?(confidence, minimum)
        minimum == :low || confidence == :high
      end

      # Entries are `[uri, reference]` pairs, not bare References, so two
      # structurally-identical References from *different* files (a
      # realistic case -- the same call shape written the same way in two
      # files) are never confused with each other during removal, the
      # same way WorkspaceIndex#remove_file_locked distinguishes same-
      # SymbolId Declarations by uri rather than by value equality.
      def remove_file_locked(uri)
        previous = @by_uri.delete(uri)
        return false unless previous

        previous.each do |reference|
          entries = @by_symbol[reference.symbol_id]
          next unless entries

          entries.reject! { |(entry_uri, _ref)| entry_uri == uri }
          @by_symbol.delete(reference.symbol_id) if entries.empty?
        end
        true
      end
    end
  end
end
