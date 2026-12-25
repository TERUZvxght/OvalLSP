# frozen_string_literal: true

require_relative "../index/symbol_id"

module Ovallsp
  module Features
    # The constants a name being typed could become: what `Shop::` holds,
    # and what a bare one reaches from where it is written.
    class ConstantNames
      Entry = Data.define(:name, :path, :kind)

      def initialize(workspace_index:, hierarchy_index:, signatures:)
        @index = workspace_index
        @hierarchy = hierarchy_index
        @signatures = signatures
      end

      # Inside `namespace` (nil for the top level), its own before what it
      # inherits.
      def in(namespace, prefix)
        holders = namespace ? [namespace, *ancestors(namespace)] : [nil]
        holders.uniq.flat_map { |holder| own(holder, prefix) }.uniq(&:name)
      end

      # Reachable by their bare name from inside `nesting`, nearest first.
      def visible(prefix, nesting:)
        scopes = nesting.map { |name| Index::SymbolId.bare_name(name) }
        scopes += ancestors(scopes.first) if scopes.first
        [*scopes, nil].uniq.flat_map { |scope| own(scope, prefix) }.uniq(&:name)
      end

      private

      def own(holder, prefix)
        found = @index.constants_under(holder && "::#{holder}", prefix) + (@signatures&.constants_under(holder, prefix) || [])
        found.map { |name, kind| Entry.new(name: name, path: holder ? "#{holder}::#{name}" : name, kind: kind) }
      end

      # `Object`'s constants are the top level's.
      def ancestors(name)
        @hierarchy.ancestors("::#{name}").filter_map(&:name_or_nil).map { |entry| Index::SymbolId.bare_name(entry) } -
          [name, "Object", "Kernel", "BasicObject"]
      end
    end
  end
end
