# frozen_string_literal: true

require "prism"

module Ovallsp
  module Models
    # The tables of a `db/schema.rb`, read rather than run: each name with
    # its columns as the Runtime Agent would report them.
    class SchemaFile < Prism::Visitor
      TIMESTAMPS = %w[created_at updated_at].freeze
      REFERENCES = %i[references belongs_to].freeze
      NOT_COLUMNS = %i[index foreign_key check_constraint exclusion_constraint unique_constraint primary_key].freeze

      attr_reader :tables

      def self.tables(source) = new.tap { |visitor| Prism.parse(source).value.accept(visitor) }.tables

      def initialize
        super
        @tables = {}
        @columns = nil
      end

      # `ActiveRecord::Schema[7.1].define` is a call whose block holds the
      # tables, so everything else is looked inside.
      def visit_call_node(node)
        if node.name == :create_table && node.receiver.nil? && node.block
          table(node)
        elsif @columns && node.receiver.is_a?(Prism::LocalVariableReadNode)
          column(node)
        else
          super
        end
      end

      private

      def table(node)
        name = text(node.arguments&.arguments&.first) or return

        options = options_of(node)
        @line = node.location.start_line - 1
        @columns = primary_key(options)
        visit_child_nodes(node.block)
        @tables[name] = @columns
      ensure
        @columns = nil
      end

      def primary_key(options)
        given = options["id"]
        return [] if given.is_a?(Prism::FalseNode)

        [{ name: text(options["primary_key"]) || "id", type: text(given) || "bigint", null: false, line: @line }]
      end

      def column(node)
        return if NOT_COLUMNS.include?(node.name)

        @line = node.location.start_line - 1
        options = options_of(node)
        null = !options["null"].is_a?(Prism::FalseNode)
        names = node.arguments&.arguments.to_a.filter_map { |argument| text(argument) }
        return TIMESTAMPS.each { |name| add(name, "datetime", false) } if node.name == :timestamps
        return add(names.first, names[1], null) if node.name == :column
        return names.each { |name| reference(name, options, null) } if REFERENCES.include?(node.name)

        names.each { |name| add(name, options.key?("array") ? "array" : node.name.to_s, null) }
      end

      def reference(name, options, null)
        add("#{name}_id", text(options["type"]) || "bigint", null)
        add("#{name}_type", "string", null) if options.key?("polymorphic")
      end

      def add(name, type, null) = @columns << { name: name, type: type, null: null, line: @line }

      def options_of(node)
        node.arguments&.arguments.to_a.grep(Prism::KeywordHashNode).flat_map(&:elements).grep(Prism::AssocNode)
            .to_h { |pair| [text(pair.key), pair.value] }
      end

      def text(node) = node.respond_to?(:unescaped) ? node.unescaped : nil
    end
  end
end
