# frozen_string_literal: true

require "prism"
require_relative "../index/source_location"

module Ovallsp
  module CodeActions
    # Where a new method goes in the class or module written at a place, and
    # what is written there.
    class MethodDefinition
      SECTIONS = %i[private protected].freeze

      # `at` is where the class's name is written. Nil for a class made some
      # other way than with `class` or `module`, which has no body to write in.
      def self.edit(document, at:, name:, arity:, singleton:, public_needed:)
        body = innermost(Prism.parse(document.text).value, document.position_to_byte_offset(at))
        return nil unless body&.end_keyword_loc

        new(document, body, "def #{'self.' if singleton}#{name}#{parameters(arity)}", public_needed).edit
      end

      def self.innermost(root, offset)
        nodes = [root]
        while (child = nodes.last.compact_child_nodes.find { |node| (node.location.start_offset...node.location.end_offset).cover?(offset) })
          nodes << child
        end
        nodes.reverse.find { |node| [Prism::ClassNode, Prism::ModuleNode].any? { |type| node.is_a?(type) } && node.constant_path.location.start_offset <= offset && offset <= node.constant_path.location.end_offset }
      end

      def self.parameters(arity)
        arity.positive? ? "(#{(1..arity).map { |i| "arg#{i}" }.join(', ')})" : ""
      end

      def initialize(document, node, header, public_needed)
        @document = document
        @node = node
        @header = header
        @public_needed = public_needed
      end

      def edit
        section = @public_needed && statements.find { |statement| section?(statement) }
        section ? above(section) : before_end
      end

      private

      def statements = @node.body.is_a?(Prism::StatementsNode) ? @node.body.body : []

      # A bare `private` makes everything below it private.
      def section?(statement)
        statement.is_a?(Prism::CallNode) && SECTIONS.include?(statement.name) && statement.receiver.nil? && statement.arguments.nil?
      end

      def above(section)
        indent = " " * section.location.start_column
        at_line(section.location.start_line, "#{indent}#{@header}\n#{indent}end\n\n")
      end

      def before_end
        closing = @node.end_keyword_loc
        if closing.start_line == @node.location.start_line
          at = Index::SourceLocation.to_range(closing, @document.text.lines)[:start]
          return { range: { start: at, end: at }, newText: "#{@header}\nend\n" }
        end

        indent = " " * (@node.location.start_column + 2)
        at_line(closing.start_line, "#{indent}#{@header}\n#{indent}end\n")
      end

      def at_line(line, text)
        at = { line: line - 1, character: 0 }
        { range: { start: at, end: at }, newText: text }
      end
    end
  end
end
