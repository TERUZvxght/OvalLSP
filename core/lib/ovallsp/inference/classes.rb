# frozen_string_literal: true

require_relative "../types"
require_relative "../index/symbol_id"

module Ovallsp
  module Inference
    # Questions about classes that need the indexes: what a constant names,
    # and whether one class descends from another.
    class Classes
      BOOLEAN_CLASSES = %w[TrueClass FalseClass].freeze

      def initialize(services)
        @services = services
        @ancestors = {}
      end

      # The class or module `written` refers to from inside `nesting`
      # (innermost first), as an absolute name when anything here knows it
      # and as written when nothing does.
      def resolve(written, nesting:, lexical_only: false)
        text = written.to_s
        return Types::Nominal.new(name: Index::SymbolId.bare_name(text), rooted: true) if text.start_with?("::")

        found = workspace_type(text, nesting, lexical_only) || declared_in_nesting(text, nesting)
        return Types::Nominal.new(name: Index::SymbolId.bare_name(found), rooted: true) if found

        alias_target = signatures&.aliased_class_name(text)
        return Types.core(alias_target) if alias_target

        Types::Nominal.new(name: text, rooted: signatures&.declares?(text) == true)
      end

      # `true`, `false`, or nil when the ancestry of `name` is not fully
      # known and the ancestor was not found in the part that is.
      def descends?(name, ancestor)
        child = Index::SymbolId.bare_name(name)
        parent = Index::SymbolId.bare_name(ancestor)
        return true if child == parent
        return true if child == "Boolean" && BOOLEAN_CLASSES.include?(parent)

        chain, complete = ancestors_of(child)
        return true if chain.include?(parent)

        complete ? false : nil
      end

      # Whether anything here declares a class or module of this name.
      def heard_of?(name)
        bare = Index::SymbolId.bare_name(name)
        @services.workspace_index.nil? || !@services.workspace_index.type_kind("::#{bare}").nil? ||
          signatures.nil? || signatures.declares?(bare) == true || @services.model_registry&.known_model?(bare) ||
          @services.hierarchy_index&.gem_index&.knows?(bare) || false
      end

      def module?(name) = @services.hierarchy_index&.module?(Index::SymbolId.bare_name(name)) || false

      private

      def signatures = @services.signatures

      def workspace_type(text, nesting, lexical_only)
        index = @services.workspace_index
        return nil unless index

        index.nested_type_name(text, nesting: nesting) ||
          (lexical_only ? nil : inherited_type(text, nesting)) ||
          exact_workspace_type(index, text)
      end

      # `Key` inside `module App`, where only a signature declares `App::Key`.
      def declared_in_nesting(text, nesting)
        return nil unless signatures

        nesting.map { |scope| "#{Index::SymbolId.bare_name(scope)}::#{text}" }.find { |name| signatures.declares?(name) }
      end

      # Only a constant whose full path is what was written. The index can
      # also guess by last segment, which is how a bare `Range` written
      # outside every namespace once became some `Shop::Range`.
      def exact_workspace_type(index, text)
        name = index.resolve_type_name("::#{text}")
        name if name && Index::SymbolId.bare_name(name) == text
      end

      # A constant the enclosing class inherits. Ruby looks through the
      # innermost enclosing class's ancestors, and only that one's.
      def inherited_type(text, nesting)
        innermost = nesting.first
        return nil unless innermost && @services.hierarchy_index

        own = Index::SymbolId.qualify_owner(innermost)
        ancestors = @services.hierarchy_index.ancestors(innermost).filter_map(&:name_or_nil)
                             .reject { |name| Index::SymbolId.qualify_owner(name) == own }
        @services.workspace_index.nested_type_name(text, nesting: ancestors)
      end

      def ancestors_of(name)
        @ancestors[name] ||= compute_ancestors(name)
      end

      def compute_ancestors(name)
        entries = @services.hierarchy_index&.ancestors("::#{name}") || []
        complete = entries.all?(&:identified?)
        names = entries.filter_map(&:name_or_nil).map { |entry| Index::SymbolId.bare_name(entry) }
        names = [name] if names.empty?
        chains = names.map { |entry| signatures&.ancestors("::#{entry}") }
        complete &&= chains.none? { |chain| chain && Signatures::Environment.unavailable?(chain) }
        declared = chains.flat_map { |chain| Array(chain) }
        chain = (names + declared).uniq
        [chain, complete && chain.include?("BasicObject")]
      end
    end
  end
end
