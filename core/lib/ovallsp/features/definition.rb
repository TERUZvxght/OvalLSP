# frozen_string_literal: true

require "prism"
require_relative "../types"
require_relative "../uri_util"
require_relative "../index/source_location"
require_relative "../index/symbol_id"
require_relative "../diagnostics/constant_lookup"
require_relative "../models/naming"
require_relative "local_variables"
require_relative "syntax_path"

module Ovallsp
  module Features
    # Where the thing under the cursor is defined, decided by what it is in
    # the syntax tree rather than by its spelling.
    #
    # `#locations` answers nil where this has nothing to say, which leaves
    # the caller its own, name-based answer, and an empty list where the
    # answer is that there is no definition.
    class Definition
      INSTANCE_VARIABLES = [
        Prism::InstanceVariableReadNode, Prism::InstanceVariableWriteNode, Prism::InstanceVariableTargetNode,
        Prism::InstanceVariableOrWriteNode, Prism::InstanceVariableAndWriteNode,
        Prism::InstanceVariableOperatorWriteNode, Prism::ClassVariableReadNode, Prism::ClassVariableWriteNode,
        Prism::ClassVariableTargetNode, Prism::ClassVariableOrWriteNode, Prism::ClassVariableAndWriteNode,
        Prism::ClassVariableOperatorWriteNode
      ].freeze
      LOADERS = %i[require require_relative load autoload].freeze
      ASSOCIATIONS = %i[belongs_to has_one has_many has_and_belongs_to_many].freeze

      # `variables` answers where an instance or class variable is assigned,
      # given the owner, whether `self` is the class, and the name; `files`
      # is a `SourceFiles`.
      def initialize(document:, analysis:, context:, query_service:, variables:, files:)
        @document = document
        @analysis = analysis
        @context = context
        @query_service = query_service
        @variables = variables
        @files = files
        @index = context.workspace_index
      end

      def locations(position)
        @path = SyntaxPath.new(@analysis.root, @document.position_to_byte_offset(position))
        node = @path.node
        case node
        when *INSTANCE_VARIABLES then variable(node)
        when Prism::ConstantReadNode, Prism::ConstantPathNode, Prism::ConstantTargetNode then constant(node.slice)
        when Prism::SuperNode, Prism::ForwardingSuperNode then overridden
        when Prism::SymbolNode then symbol(node)
        when Prism::StringNode then string(node)
        when Prism::CallNode then call(node)
        else local
        end
      end

      private

      def local
        variables = LocalVariables.of(@analysis.root)
        found = variables.binding_at(@path.offset)
        found && [here(found.location)]
      end

      def variable(node)
        location = node.respond_to?(:name_loc) ? node.name_loc : node.location
        return nil unless @path.covers?(location)

        @variables.call(@path.nesting.first, @path.singleton?, node.name.to_s)
      end

      def constant(written)
        name = constants.resolve(written, nesting: @path.nesting)
        return nil unless name

        own, others = declarations_of(name).partition { |found| !@index.library?(found[:uri]) }
        found = own + others
        declared = @context.signatures&.declaration_location(name)
        found = [declared, *found] if declared && own.empty?
        found.empty? ? nil : found
      end

      def declarations_of(name)
        classes = @index.class_declarations(name).map { |found| { uri: found[:uri], range: found[:name_range] || found[:range] } }
        return classes unless classes.empty?

        scope, _, simple = name.rpartition("::")
        owner = scope.empty? ? nil : "::#{scope}"
        symbol = Index::SymbolId.new(kind: :constant, owner: owner, name: simple, discriminator: nil)
        @index.declarations_with_uri(symbol).map { |uri, found| { uri: uri, range: found.name_location || found.location } }
      end

      # The method `super` calls: the next one up from the class it is
      # written in.
      def overridden
        definition = @path.method
        owner = @path.nesting.first
        return nil unless definition && owner

        ancestors = @context.hierarchy_index.ancestors(owner, singleton: @path.singleton?).filter_map(&:name_or_nil)
        above = ancestors.drop_while { |name| !same?(name, owner) }.reject { |name| same?(name, owner) }
        above.lazy.map { |name| methods_of(name, definition.name.to_s, singleton: @path.singleton?) }
             .find(&:any?) || []
      end

      def same?(name, other) = Index::SymbolId.bare_name(name) == Index::SymbolId.bare_name(other)

      def methods_of(owner, name, singleton: false)
        type = Types.core(Index::SymbolId.bare_name(owner))
        type = Types.class_of(type) if singleton
        @query_service.definitions_of(type, name)
      end

      def call(node)
        return local if node.message_loc.nil? || !@path.covers?(node.message_loc)

        receiver, = @analysis.call_at(node)
        return nil unless receiver

        name = node.name.to_s
        found = definitions(receiver, name)
        found = definitions(receiver, name.delete_suffix("=")) if found.empty? && node.attribute_write?
        found.empty? ? nil : found
      end

      def definitions(receiver, name) = @query_service.definitions_of(receiver, name)

      # `map(&:label)`, `before_action :authenticate`, `method(:go)`.
      def symbol(node)
        name = node.unescaped
        if @path.parent.is_a?(Prism::BlockArgumentNode)
          receiver, = @analysis.call_at(node)
          return receiver ? definitions(receiver, name) : nil
        end

        call = @path.innermost(Prism::CallNode)
        return nil unless call && call.receiver.nil? && call.arguments&.arguments&.any? { |argument| holds?(argument, node) }
        return constant(association_class(call, name)) if ASSOCIATIONS.include?(call.name)
        return rendered(name, partial: false) if call.name == :render

        owner = @path.nesting.first
        return nil unless owner

        sides = @path.singleton? && @path.method.nil? ? [false, true] : [@path.singleton?]
        sides.lazy.map { |singleton| methods_of(owner, name, singleton: singleton) }.find(&:any?)
      end

      def holds?(node, inner)
        node.location.start_offset <= inner.location.start_offset && inner.location.end_offset <= node.location.end_offset
      end

      # `has_many :line_items` is `LineItem`, or what `class_name:` says.
      def association_class(call, name)
        options = call.arguments.arguments.grep(Prism::KeywordHashNode).flat_map(&:elements).grep(Prism::AssocNode)
        given = options.find { |option| option.key.is_a?(Prism::SymbolNode) && option.key.unescaped == "class_name" }
        return given.value.unescaped if given&.value.is_a?(Prism::StringNode)

        many = %i[has_many has_and_belongs_to_many].include?(call.name)
        Models::Naming.class_name(name, plural: many)
      end

      def string(node)
        call = @path.innermost(Prism::CallNode)
        return nil unless call && call.receiver.nil?
        return file(@files.required(node.unescaped, from: relative_to(call))) if LOADERS.include?(call.name)
        return nil unless call.name == :render

        key = @path.innermost(Prism::AssocNode)&.key
        partial = key ? key.is_a?(Prism::SymbolNode) && key.unescaped == "partial" : view?
        rendered(node.unescaped, partial: partial)
      end

      def relative_to(call) = call.name == :require_relative ? path_of_document : nil

      def rendered(name, partial:) = file(@files.rendered(name, directory: views_directory, partial: partial))

      def view? = path_of_document&.include?("/app/views/")

      def views_directory
        path = path_of_document or return nil

        path[%r{/app/views/(.+)/[^/]+\z}, 1] || path[%r{/app/controllers/(.+)_controller\.rb\z}, 1]
      end

      def path_of_document = UriUtil.to_path(@document.uri)

      def file(path)
        return nil unless path

        start = { line: 0, character: 0 }
        [{ uri: UriUtil.from_path(path), range: { start: start, end: start } }]
      end

      def here(location)
        @lines ||= @document.text.lines
        { uri: @document.uri, range: Index::SourceLocation.to_range(location, @lines) }
      end

      def constants = @constants ||= Diagnostics::ConstantLookup.new(@context)
    end
  end
end
