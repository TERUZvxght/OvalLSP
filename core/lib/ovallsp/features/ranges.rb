# frozen_string_literal: true

require "prism"
require_relative "../index/source_location"
require_relative "syntax_path"

module Ovallsp
  module Features
    # What folds, and what expanding a selection takes in next: both are
    # read off the syntax tree.
    module Ranges
      # Folds down to the line that closes it, which stays in sight.
      CLOSED = [
        Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode, Prism::DefNode, Prism::BlockNode,
        Prism::LambdaNode, Prism::CaseNode, Prism::CaseMatchNode, Prism::WhileNode, Prism::UntilNode,
        Prism::ForNode, Prism::BeginNode, Prism::ArrayNode, Prism::HashNode, Prism::PreExecutionNode, Prism::PostExecutionNode
      ].freeze
      CLAUSES = [Prism::WhenNode, Prism::InNode, Prism::RescueNode, Prism::EnsureNode].freeze
      STRINGS = [Prism::StringNode, Prism::InterpolatedStringNode, Prism::XStringNode, Prism::InterpolatedXStringNode].freeze
      REQUIRES = %i[require require_relative].freeze

      # The folds of one file, as LSP `FoldingRange`s.
      class Folds < Prism::Visitor
        def self.of(parsed)
          visitor = new
          parsed.value.accept(visitor)
          visitor.comments(parsed.comments)
          visitor.found.uniq { |fold| fold[:startLine] }.sort_by { |fold| fold[:startLine] }
        end

        attr_reader :found

        def initialize
          super
          @found = []
        end

        (CLOSED + CLAUSES + STRINGS).each do |type|
          define_method("visit_#{type.type}") do |node|
            fold_node(node)
            visit_child_nodes(node)
          end
        end

        def visit_if_node(node) = conditional(node, node.subsequent)
        def visit_unless_node(node) = conditional(node, node.else_clause)

        def visit_else_node(node)
          fold(node.location.start_line, node.location.end_line - 1)
          visit_child_nodes(node)
        end

        def visit_call_node(node)
          fold(node.opening_loc.start_line, node.closing_loc.start_line - 1) if node.opening_loc && node.closing_loc
          visit_child_nodes(node)
        end

        def visit_statements_node(node)
          node.body.chunk_while { |one, other| required?(one) && required?(other) }.each do |group|
            fold(group.first.location.start_line, group.last.location.end_line, "imports") if required?(group.first)
          end
          visit_child_nodes(node)
        end

        def comments(comments)
          whole = comments.reject(&:trailing?)
          whole.grep(Prism::EmbDocComment).each { |comment| fold(comment.location.start_line, comment.location.end_line - 1, "comment") }
          whole.grep(Prism::InlineComment).slice_when { |one, other| other.location.start_line != one.location.start_line + 1 }
               .each { |group| fold(group.first.location.start_line, group.last.location.start_line, "comment") }
        end

        private

        def required?(node) = node.is_a?(Prism::CallNode) && node.receiver.nil? && REQUIRES.include?(node.name)

        def conditional(node, otherwise)
          last = otherwise ? otherwise.location.start_line : node.location.end_line
          fold(node.location.start_line, last - 1)
          visit_child_nodes(node)
        end

        def fold_node(node)
          location = node.location
          last = CLOSED.include?(node.class) ? location.end_line - 1 : last_line(node)
          fold(location.start_line, last)
        end

        def last_line(node)
          return node.location.end_line unless STRINGS.include?(node.class)
          return node.location.end_line - 1 unless node.respond_to?(:heredoc?) && node.heredoc?

          node.closing_loc.start_line - 1
        end

        def fold(first, last, kind = nil)
          return unless last > first

          @found << { startLine: first - 1, endLine: last - 1, kind: kind }.compact
        end
      end

      module_function

      def folds(source) = Folds.of(Prism.parse(source))

      # The LSP `SelectionRange` at `offset`: the innermost node, whose
      # parent is the next one out.
      def selection(root, offset, lines)
        ranges = SyntaxPath.new(root, offset).nodes.map { |node| Index::SourceLocation.to_range(node.location, lines) }.uniq
        ranges.reduce(nil) { |parent, range| parent ? { range: range, parent: parent } : { range: range } }
      end
    end
  end
end
