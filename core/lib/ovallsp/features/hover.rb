# frozen_string_literal: true

require "prism"
require_relative "../types"
require_relative "../uri_util"
require_relative "../index/symbol_id"
require_relative "../diagnostics/constant_lookup"
require_relative "definition"
require_relative "local_variables"
require_relative "syntax_path"

module Ovallsp
  module Features
    # What is under the cursor: how it is called or declared, its type, and
    # what its author wrote about it.
    class Hover
      # `title` is Ruby to read (`item: Shop::Item`, `label(short:)`), `type`
      # what it evaluates to, `location` where it is defined.
      Card = Data.define(:title, :type, :overloads, :origin, :location, :documentation) do
        def initialize(title: nil, type: nil, overloads: [], origin: nil, location: nil, documentation: nil)
          super
        end

        def empty? = title.nil? && type.nil? && overloads.empty?

        # For a client that shows text as it comes.
        def to_plain
          lines = [overloads.first, type || (title if overloads.empty?)].compact
          lines << "Origin: #{origin}" if origin
          lines << "Defined: #{location[:uri]}:#{location[:range][:start][:line] + 1}" if location
          lines += ["", documentation] if documentation
          lines.join("\n")
        end

        def to_markdown
          [code, GENERATED.include?(origin) ? "*#{origin}*" : nil, documentation, defined_in].compact.join("\n\n")
        end

        private

        def code
          lines = overloads.first(MAX_OVERLOADS)
          lines << "# and #{overloads.length - MAX_OVERLOADS} more" if overloads.length > MAX_OVERLOADS
          if lines.empty? then lines << (title || type)
          elsif type && lines.length == 1 && !lines.first.include?(" -> ") then lines = ["#{lines.first} -> #{type}"]
          elsif type then lines << "# => #{type}"
          end
          "```ruby\n#{lines.join("\n")}\n```"
        end

        def defined_in
          return nil unless location

          line = location[:range][:start][:line] + 1
          "[#{File.basename(UriUtil.to_path(location[:uri]).to_s)}:#{line}](#{location[:uri]}#L#{line})"
        end
      end

      MAX_OVERLOADS = 4
      ORIGINS = {
        source: "source declaration", model_column: "Active Record column",
        model_association: "Active Record association", signature: "RBS/Gem signature"
      }.freeze
      # Said even where there is a link to the definition, which for these
      # is not a method.
      GENERATED = ORIGINS.values_at(:model_column, :model_association).freeze

      # `documentation` reads the comment above a location. Without a
      # document there is no cursor to ask about, only names.
      def initialize(context:, query_service:, documentation:, document: nil, analysis: nil)
        @document = document
        @analysis = analysis
        @context = context
        @query_service = query_service
        @documentation = documentation
      end

      def card(position)
        @offset = @document.position_to_byte_offset(position)
        @path = SyntaxPath.new(@analysis.root, @offset)
        node = @path.node
        case node
        when Prism::ConstantReadNode, Prism::ConstantPathNode, Prism::ConstantTargetNode then constant_here(node.slice)
        when Prism::ConstantWriteNode, Prism::ConstantOrWriteNode
          @path.covers?(node.name_loc) ? constant_here(node.name.to_s) : expression
        when *Definition::INSTANCE_VARIABLES then named(node.name)
        when Prism::DefNode then @path.covers?(node.name_loc) ? definition(node) : local
        when Prism::CallNode then @path.covers?(node.message_loc) ? call(node) : expression
        when Prism::SymbolNode then symbol(node)
        else local
        end
      end

      def constant(name, type = nil)
        kind = class_kind(name)
        location = declaration(name, kind)
        title = kind ? "#{kind} #{name}#{superclass(name, kind)}" : "#{name}#{": #{type}" if type}"
        Card.new(title: title, type: type || (kind && "ClassOf[#{name}]"), location: location,
                 documentation: location && @documentation.call(location))
      end

      def method(receiver, name, type = nil)
        location = @query_service.definitions_of(receiver, name).first
        signatures = @query_service.signatures_of(receiver, name).filter_map { |signature| signature[:label] }
        return Card.new(type: known(type)) if location.nil? && signatures.empty?

        member = @query_service.members_of(receiver, prefix: name).find { |found| found.name == name }
        Card.new(
          type: known(type), overloads: signatures,
          title: name, origin: member && ORIGINS[member.origin], location: location,
          documentation: location && @documentation.call(location)
        )
      end

      private

      def expression = Card.new(type: known(@analysis.type_at(@offset)))

      def known(type) = type.nil? || type.is_a?(Types::Unknown) ? nil : Types.display(type)

      def named(name, type = @analysis.type_at(@offset))
        type = known(type)
        type ? Card.new(title: "#{name}: #{type}", type: type) : Card.new
      end

      def local
        found = LocalVariables.of(@analysis.root).at(@offset)
        found ? named(found.name, local_type(found)) : expression
      end

      # A parameter is not an expression, so its type is what the scope it
      # opens says.
      def local_type(found)
        type = @analysis.type_at(@offset)
        return type unless found.parameter

        inside = found.scope.body&.location&.start_offset || found.scope.location.end_offset
        @analysis.scope_at(inside)&.env&.fetch(found.name, nil) || type
      end

      def constant_here(written)
        name = Diagnostics::ConstantLookup.new(@context).resolve(written, nesting: @path.nesting)
        type = known(@analysis.type_at(@offset))
        name ? constant(name, type) : Card.new(type: type)
      end

      def class_kind(name)
        kind = @context.workspace_index.type_kind("::#{name}")
        return kind if %i[class module].include?(kind)
        return nil unless @context.signatures&.declares?("::#{name}")

        @context.hierarchy_index.module?(name) ? :module : :class
      end

      def superclass(name, kind)
        return nil unless kind == :class

        parent = @context.hierarchy_index.ancestors("::#{name}").find { |entry| entry.origin == :superclass }&.name_or_nil
        " < #{Index::SymbolId.bare_name(parent)}" if parent
      end

      def declaration(name, kind)
        index = @context.workspace_index
        found = kind ? index.class_declarations(name) : value_declarations(name)
        found = found.sort_by { |location| [index.library?(location[:uri]) ? 1 : 0, @documentation.call(location) ? 0 : 1] }
        found.first || @context.signatures&.declaration_location(name)
      end

      def value_declarations(name)
        scope, _, simple = name.rpartition("::")
        symbol = Index::SymbolId.new(kind: :constant, owner: scope.empty? ? nil : "::#{scope}", name: simple, discriminator: nil)
        @context.workspace_index.declarations_with_uri(symbol).map { |uri, found| { uri: uri, range: found.location } }
      end

      def definition(node)
        owner = @path.nesting.first || "::Object"
        singleton = @path.singleton?
        type = Types.core(Index::SymbolId.bare_name(owner))
        type = Types.class_of(type) if singleton
        method(type, node.name.to_s, returned(owner, node, singleton))
      end

      def returned(owner, node, singleton)
        symbol = Index::SymbolId.new(kind: singleton ? :singleton_method : :instance_method, owner: owner,
                                     name: node.name.to_s, discriminator: nil)
        @context.local_inferencer.services.method_analyzer&.summarize(symbol_id: symbol)&.return_type
      end

      def call(node)
        receiver, = @analysis.call_at(node)
        receiver ? method(receiver, node.name.to_s, @analysis.type_at(@offset)) : expression
      end

      def symbol(node)
        receiver, = @analysis.call_at(node)
        receiver && @path.parent.is_a?(Prism::BlockArgumentNode) ? method(receiver, node.unescaped) : expression
      end
    end
  end
end
