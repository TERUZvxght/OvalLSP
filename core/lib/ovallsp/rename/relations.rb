# frozen_string_literal: true

require_relative "../index/symbol_id"

module Ovallsp
  module Rename
    # Which classes and modules are on one chain: what one calls a method,
    # or a variable, the other does too.
    class Relations
      def initialize(hierarchy)
        @hierarchy = hierarchy
      end

      # **Both sides qualified.** `WorkspaceIndex#method_owners` answers
      # with stored owners, which are qualified (`::Object`), and
      # `HierarchyIndex#ancestors` names its entries bare (`Object`) --
      # so a workspace `class Object; def blank?` was never seen as the
      # other end of an override.
      def related?(owner, other)
        wanted = Index::SymbolId.qualify_owner(other)
        mine = Index::SymbolId.qualify_owner(owner)
        qualified_owners(owner).include?(wanted) || qualified_owners(other).include?(mine)
      end

      def qualified_owners(owner)
        inherited_owners(owner).map { |name| Index::SymbolId.qualify_owner(name) }
      end

      # `Object`, `Kernel` and `BasicObject` are left in: a workspace method
      # named after one of theirs really does override it.
      def inherited_owners(owner)
        return [] unless @hierarchy && owner

        @hierarchy.ancestors(owner).select(&:identified?).map(&:name)
                  .reject { |name| Index::SymbolId.bare_name(name) == Index::SymbolId.bare_name(owner) }
      end
    end
  end
end
