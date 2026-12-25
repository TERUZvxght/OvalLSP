# frozen_string_literal: true

require_relative "../index/symbol_id"

module Ovallsp
  module Features
    # What a class is built from, what is built from it, and which of those
    # write a method again.
    class TypeHierarchy
      ICONS = { class: 5, module: 11 }.freeze
      OBJECT_CHAIN = %w[Object Kernel BasicObject].freeze
      MAX_SUBTYPES = 500

      def initialize(workspace_index:, hierarchy_index:, signatures:)
        @index = workspace_index
        @hierarchy = hierarchy_index
        @signatures = signatures
      end

      # The LSP `TypeHierarchyItem` of a class or module, nil for a name
      # nothing declares.
      def item(name)
        bare = Index::SymbolId.bare_name(name)
        found = @index.class_declarations(bare).min_by { |location| @index.library?(location[:uri]) ? 1 : 0 }
        found ||= @signatures&.declaration_location(bare)&.then { |location| location.merge(name_range: nil) }
        return nil unless found

        { name: bare, kind: ICONS.fetch(@index.type_kind("::#{bare}"), 5), uri: found[:uri], range: found[:range],
          selectionRange: found[:name_range] || found[:range], data: { name: bare } }
      end

      # One step up: the superclass and what is mixed in.
      def supertypes(name) = @hierarchy.direct_supertypes(name).filter_map { |parent| item(parent) }

      def subtypes(name) = @hierarchy.direct_subtypes(name).filter_map { |child| item(child) }

      # Every class below `name`, nearest first.
      def descendants(name)
        found = [Index::SymbolId.bare_name(name)]
        found.each do |current|
          break if found.length > MAX_SUBTYPES

          found.concat(@hierarchy.direct_subtypes(current).map { |child| Index::SymbolId.bare_name(child) } - found)
        end
        found.drop(1)
      end

      # Where a class's subclasses are, or where they write a method again.
      def implementations(symbol)
        return class_implementations(symbol.name) if ICONS.key?(symbol.kind)
        return [] unless symbol.owner

        descendants(symbol.owner).flat_map do |child|
          @index.declarations_with_uri(symbol.with(owner: "::#{child}"))
                .map { |uri, found| { uri: uri, range: found.name_location || found.location } }
        end
      end

      private

      def class_implementations(name)
        descendants(name).flat_map do |child|
          @index.class_declarations(child).map { |found| { uri: found[:uri], range: found[:name_range] || found[:range] } }
        end
      end
    end
  end
end
