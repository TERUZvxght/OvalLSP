# frozen_string_literal: true

require "prism"

module Ovallsp
  module Features
    # The nodes around a byte offset, outermost first: what the cursor is on
    # and everything it is inside of.
    class SyntaxPath
      NAMESPACES = [Prism::ClassNode, Prism::ModuleNode].freeze
      # Where a local variable stops being visible.
      HARD_SCOPES = [Prism::ProgramNode, Prism::DefNode, Prism::ClassNode, Prism::ModuleNode,
                     Prism::SingletonClassNode].freeze
      SCOPES = [*HARD_SCOPES, Prism::BlockNode, Prism::LambdaNode].freeze

      attr_reader :nodes, :offset

      def initialize(root, offset)
        @offset = offset
        @nodes = [root]
        while (child = @nodes.last.compact_child_nodes.reverse.find { |node| covers?(node.location) })
          @nodes << child
        end
      end

      def node = @nodes.last
      def parent = @nodes[-2]
      def innermost(*types) = @nodes.reverse.find { |node| types.any? { |type| node.is_a?(type) } }
      def covers?(location) = !location.nil? && location.start_offset <= @offset && @offset <= location.end_offset

      # The namespaces around the node, innermost first and absolute.
      def nesting
        names = []
        namespaces.each { |node| names << SyntaxPath.within(names.last, node.constant_path.slice) }
        names.reverse
      end

      # `Item` inside `Shop` is `::Shop::Item`; `::Item` is itself anywhere.
      def self.within(outer, written)
        written.start_with?("::") ? written : "#{outer}::#{written}"
      end

      def method = innermost(Prism::DefNode)

      # Whether `self` here is the class rather than one of its instances.
      def singleton?
        definition = method
        return true if definition.nil? || definition.receiver.is_a?(Prism::SelfNode)

        inside = @nodes.take_while { |node| !node.equal?(definition) }
        inside.reverse.find { |node| [*NAMESPACES, Prism::SingletonClassNode].any? { |type| node.is_a?(type) } }
              .is_a?(Prism::SingletonClassNode)
      end

      private

      # A class's own name and superclass are read outside of it.
      def namespaces
        @nodes.each_cons(2).filter_map do |node, child|
          node if NAMESPACES.any? { |type| node.is_a?(type) } && child.equal?(node.body)
        end
      end
    end
  end
end
