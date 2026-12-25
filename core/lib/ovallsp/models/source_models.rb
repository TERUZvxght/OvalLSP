# frozen_string_literal: true

require "prism"
require_relative "../index/symbol_id"
require_relative "../uri_util"
require_relative "naming"
require_relative "schema_file"

module Ovallsp
  module Models
    # The application's models as its own source describes them: the schema
    # file's columns and the associations each class declares. What the
    # Runtime Agent says replaces this; until it does, and where it cannot
    # run, this is what is known.
    class SourceModels
      SCHEMA = "db/schema.rb"
      ROOTS = %w[ApplicationRecord ActiveRecord::Base].freeze
      MACROS = %i[belongs_to has_one has_many has_and_belongs_to_many].freeze

      # What one class body says about its table and associations.
      class Body < Prism::Visitor
        attr_reader :found

        def initialize
          super
          @names = []
          @found = Hash.new { |hash, name| hash[name] = { table: nil, associations: [], casts: [] } }
        end

        def visit_class_node(node) = named(node) { visit(node.body) }
        def visit_module_node(node) = named(node) { visit(node.body) }
        def visit_def_node(_node) = nil

        def visit_call_node(node)
          if node.name == :table_name= && node.receiver.is_a?(Prism::SelfNode)
            @found[current][:table] = literal(node.arguments.arguments.first)
          elsif MACROS.include?(node.name) && node.receiver.nil?
            associate(node)
          elsif node.receiver.nil?
            cast(node)
          end
          super
        end

        private

        def named(node)
          @names.push(node.constant_path.slice.delete_prefix("::"))
          yield
        ensure
          @names.pop
        end

        def current = @names.join("::")

        def associate(node)
          name = literal(node.arguments&.arguments&.first) or return

          options = node.arguments.arguments.grep(Prism::KeywordHashNode).flat_map(&:elements).grep(Prism::AssocNode)
                        .to_h { |pair| [literal(pair.key), pair.value] }
          return if options.key?("polymorphic")

          @found[current][:associations] << { name: name, macro: node.name, written: class_of(node, name, options),
                                              line: node.location.start_line - 1,
                                              optional: options["optional"].is_a?(Prism::TrueNode) }
        end

        # The attributes whose value is not what the column holds.
        def cast(node)
          arguments = node.arguments&.arguments.to_a
          case node.name
          when :enum then enum_names(arguments).each { |name| typed(name, "string", node) }
          when :attribute then typed(literal(arguments.first), literal(arguments[1]), node)
          when :serialize, :store, :mount_uploader, :composed_of then typed(literal(arguments.first), nil, node)
          end
        end

        def typed(name, type, node)
          @found[current][:casts] << { name: name, type: type, line: node.location.start_line - 1 } if name
        end

        def enum_names(arguments)
          first = arguments.first
          return [literal(first)].compact unless first.is_a?(Prism::KeywordHashNode)

          first.elements.grep(Prism::AssocNode).filter_map { |pair| literal(pair.key) }.reject { |name| name.start_with?("_") }
        end

        def class_of(node, name, options)
          return literal(options["class_name"]) if options.key?("class_name")

          source = literal(options["source"]) || name
          Naming.class_name(source, plural: %i[has_many has_and_belongs_to_many].include?(node.name))
        end

        def literal(node) = node.respond_to?(:unescaped) ? node.unescaped : nil
      end

      def initialize(root:, workspace_index:, hierarchy_index:)
        @root = root
        @index = workspace_index
        @hierarchy = hierarchy_index
        @bodies = {}
        @schema = nil
      end

      # By model name, what the Agent would have answered. `source` reads a
      # file's text given its uri.
      def responses(&source)
        tables = schema_tables
        records.to_h { |name| [name, describe(name, tables, &source)] }
      end

      private

      def at(uri, line)
        start = { line: line, character: 0 }
        { uri: uri, range: { start: start, end: start } }
      end

      def records
        @index.own_class_names.map { |name| Index::SymbolId.bare_name(name) }
              .select { |name| !ROOTS.include?(name) && parents(name).any? { |parent| ROOTS.include?(parent) } }
      end

      def parents(name)
        @hierarchy.ancestors("::#{name}").filter_map(&:name_or_nil).map { |parent| Index::SymbolId.bare_name(parent) } - [name]
      end

      def describe(name, tables, &source)
        lineage = [name, *parents(name).take_while { |parent| !ROOTS.include?(parent) }]
        said = lineage.flat_map { |member| bodies_of(member, &source) }
        table = table_of(lineage, said, tables)
        associations = said.flat_map { |body| body[:associations] }.uniq { |association| association[:name] }
        { tableName: table, columns: columns_of(tables.fetch(table, []), said), partial: true,
          associations: associations.map { |association| association.merge(className: resolve(association[:written], name)) } }
      end

      def columns_of(columns, said)
        schema = UriUtil.from_path(File.join(@root, SCHEMA))
        stored = columns.to_h { |column| [column[:name], column.merge(location: at(schema, column[:line]))] }
        said.flat_map { |body| body[:casts] }.reverse_each do |cast|
          held = stored[cast[:name]] || { null: true, location: cast[:location] }
          stored[cast[:name]] = held.merge(name: cast[:name], type: cast[:type], cast: true)
        end
        stored.values
      end

      # A class below another model is stored in that one's table.
      def table_of(lineage, said, tables)
        written = said.filter_map { |body| body[:table] }.first
        return written if written

        lineage.flat_map { |name| [Naming.underscore(name.gsub("::", "")).then { |whole| Naming.pluralized(whole) }, Naming.table_name(name)] }
               .find { |table| tables.key?(table) }
      end

      def resolve(written, name)
        nesting = name.split("::").then { |parts| parts.each_index.map { |last| "::#{parts[0..last].join("::")}" }.reverse }
        Index::SymbolId.bare_name(@index.nested_type_name(written, nesting: nesting) || written)
      end

      def bodies_of(name, &source)
        @index.class_declarations(name).filter_map do |declared|
          uri = declared[:uri]
          next if @index.library?(uri)

          body = bodies_in(uri, &source)[name] or next
          body.merge(%i[associations casts].to_h do |kind|
            [kind, body[kind].map { |found| found.merge(location: at(uri, found[:line])) }]
          end)
        end
      end

      def bodies_in(uri)
        hash = @index.summary_for_uri(uri)&.content_hash
        held = @bodies[uri]
        return held.last if held && held.first == hash

        visitor = Body.new
        Prism.parse(yield(uri).to_s).value.accept(visitor)
        (@bodies[uri] = [hash, visitor.found.to_h]).last
      end

      def schema_tables
        path = File.join(@root, SCHEMA)
        return {} unless File.file?(path)

        stamp = File.mtime(path)
        @schema = [stamp, SchemaFile.tables(File.read(path, encoding: Encoding::UTF_8))] unless @schema&.first == stamp
        @schema.last
      end
    end
  end
end
