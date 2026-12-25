# frozen_string_literal: true

require "monitor"
require "prism"
require_relative "../types"
require_relative "../uri_util"
require_relative "../index/symbol_id"
require_relative "../models/naming"

module Ovallsp
  module Views
    # What a partial starts out knowing: the locals it is given and the
    # instance variables of whatever renders it, read from the `render`
    # calls of the project.
    #
    # `certain` names the ones a report may be made about: every place that
    # renders the partial gives one, and the type of each is known.
    class PartialLocals
      PARTIAL = %r{/app/views/(?<folder>.+)/_(?<name>[^/.]+)\.[^/]*\z}
      RENDERS = %r{/app/(?:views|controllers|helpers|components)/}
      # A `render` call: the partial it names, or the node of what it
      # renders, with the nodes of the locals it gives.
      Site = Data.define(:key, :object, :locals, :collection)
      Answer = Data.define(:types, :certain)
      NOTHING = Answer.new(types: {}.freeze, certain: [].freeze)
      ITERATED = %w[Array Relation CollectionProxy].freeze
      MAX_SITES = 30

      # `read` answers the Ruby of a file, a template's included.
      # `environment` answers what a template starts out knowing.
      def initialize(workspace_index:, local_inferencer:, read:, environment:)
        @index = workspace_index
        @inferencer = local_inferencer
        @read = read
        @environment = environment
        @sites = {}
        @asking = []
        @monitor = Monitor.new
        @answers = {}
      end

      # Names to types, `@` names among them; nil for what is no partial.
      def environment_of(uri) = answer(uri)&.types

      # The same, of what is certain.
      def certain_of(uri) = answer(uri)&.then { |answer| answer.types.slice(*answer.certain) }

      # Whether a view is drawn from anywhere but `controller`'s own.
      def drawn_elsewhere?(view, controller)
        sources.any? do |uri, generation|
          uri != controller && sites_of(uri, generation)&.last.to_a.any? { |site| site.key == view }
        end
      end

      private

      def answer(uri)
        match = PARTIAL.match(UriUtil.to_path(uri) || uri) or return nil
        @monitor.synchronize do
          # A partial that renders itself, or what renders it.
          next NOTHING if @asking.include?(uri)
          next resolve(uri, match) unless @asking.empty?

          generation = @inferencer.generation
          @answers = { generation: generation } unless @answers[:generation] == generation
          @answers[uri] ||= resolve(uri, match)
        end
      end

      def resolve(uri, match)
        @asking.push(uri)
        name = match[:name]
        environments = matching_sites(match[:folder], name).first(MAX_SITES).map { |document, site| passed(document, site, name) }
        found = joined(environments)
        certain = found.keys.select { |given| !Types.uncertain?(found[given]) && environments.all? { |one| one.key?(given) } }
        found[name] = by_convention(name) if found[name].nil? || found[name].is_a?(Types::Unknown)
        types = declared(uri).merge(found.compact) { |_, default, passed| passed.is_a?(Types::Unknown) ? default : passed }
        Answer.new(types: types, certain: certain)
      ensure
        @asking.pop
      end

      def joined(environments)
        environments.flat_map(&:keys).uniq.to_h do |variable|
          [variable, Types.normalize_union(environments.filter_map { |environment| environment[variable] })]
        end
      end

      # `_post` is what `render @posts` and `render post` draw.
      def by_convention(name)
        written = Models::Naming.class_name(name)
        found = @index.resolve_type_name(written)
        Types.core(written) if found && Index::SymbolId.bare_name(found) == written && @index.type_kind(found) == :class
      end

      def matching_sites(folder, name)
        sources.flat_map do |uri, generation|
          document, sites = sites_of(uri, generation)
          here = folder_of(uri)
          (sites || []).select { |site| draws?(site, document, here, folder, name) }.map { |site| [document, site] }
        end
      end

      def draws?(site, document, here, folder, name)
        return named?(site.key, here, folder, name) if site.key

        record = element(type_of(document, site.object))
        record && Models::Naming.table_name(record.name) == folder.split("/").last &&
          Models::Naming.underscore(record.name.split("::").last) == name
      end

      def named?(key, here, folder, name)
        return key == "#{folder}/#{name}" if key.include?("/")

        key == name && (here == folder || folder == "application" || here.nil?)
      end

      def passed(document, site, name)
        environment = @environment.call(document.uri).select { |variable, _| variable.start_with?("@") }
        site.locals.each { |local, node| environment[local] = type_of(document, node) }
        if site.collection
          local, node = site.collection
          environment[local || name] = element(type_of(document, node)) || Types::UNKNOWN
          environment["#{local || name}_counter"] = Types.core("Integer")
        elsif site.object
          type = type_of(document, site.object)
          environment[name] = element(type) || type
        end
        environment
      end

      def element(type)
        case type
        when Types::Union then element(Types.remove_nil(type)) unless Types.remove_nil(type).is_a?(Types::Union)
        when Types::Generic then type.type_arg if ITERATED.include?(type.name) && type.type_arg.is_a?(Types::Nominal)
        when Types::Nominal then type unless type == Types::NIL
        end
      end

      def type_of(document, node)
        @inferencer.analysis_of(document, @environment.call(document.uri))
                   .type_of_span(node.location.start_offset, node.location.end_offset)
      end

      # `<%# locals: (post:, compact: false) -%>`: every name, and the type
      # of what a default says.
      def declared(uri)
        text = @read.call(uri, raw: true)&.text or return {}
        written = text[/<%#\s*locals:\s*(\(.*?\))\s*-?%>/m, 1] or return {}

        definition = Prism.parse("def locals#{written} = nil").value.statements.body.first
        (definition.parameters&.keywords || []).to_h do |keyword|
          value = keyword.is_a?(Prism::OptionalKeywordParameterNode) ? literal(keyword.value) : Types::UNKNOWN
          [keyword.name.to_s, value]
        end
      end

      LITERALS = {
        Prism::StringNode => "String", Prism::IntegerNode => "Integer", Prism::SymbolNode => "Symbol", Prism::FloatNode => "Float",
        Prism::TrueNode => "Boolean", Prism::FalseNode => "Boolean"
      }.freeze

      def literal(node)
        name = LITERALS[node.class]
        name ? Types.core(name) : Types::UNKNOWN
      end

      # The files that may render something, with what tells one state of a
      # file from the next.
      def sources
        @index.uris_by_source(:disk).chain(@index.uris_by_source(:buffer)).uniq.filter_map do |uri|
          [uri, @index.summary_for_uri(uri)&.content_hash] if RENDERS.match?(uri)
        end
      end

      # The document of a file and its `render` calls, nil where it has none.
      def sites_of(uri, generation)
        kept = @sites[uri]
        return kept[1] if kept && kept[0] == generation

        document = @read.call(uri)
        sites = document && document.text.include?("render") ? RenderCalls.in(document) : []
        answer = sites.empty? ? nil : [document, sites]
        @sites[uri] = [generation, answer]
        answer
      end

      def folder_of(uri)
        path = UriUtil.to_path(uri) || uri
        path[%r{/app/views/(.+)/[^/]+\z}, 1] || path[%r{/app/controllers/(.+)_controller\.rb\z}, 1]
      end

      class RenderCalls < Prism::Visitor
        def self.in(document) = new.tap { |visitor| Prism.parse(document.text).value.accept(visitor) }.sites

        attr_reader :sites

        def initialize
          super
          @sites = []
        end

        def visit_call_node(node)
          read(node) if node.name == :render
          super
        end

        private

        def read(node)
          first, *rest = node.arguments&.arguments
          options = pairs([first, *rest].grep(Prism::KeywordHashNode).last)
          if first.is_a?(Prism::KeywordHashNode)
            by_options(options)
          elsif first.is_a?(Prism::StringNode)
            add(first.unescaped, nil, options)
          elsif first
            add(nil, first, options)
          end
        end

        def by_options(options)
          whole = options["template"]
          add(whole.unescaped, nil, {}) if whole.is_a?(Prism::StringNode)
          named = options["partial"]
          return unless named.is_a?(Prism::StringNode)

          as = options["as"].unescaped if options["as"].respond_to?(:unescaped)
          collection = [as, options["collection"]] if options["collection"]
          locals = pairs(options["locals"])
          locals = locals.merge(as => options["object"]) if as && options["object"]
          add(named.unescaped, collection ? nil : (options["object"] unless as), locals, collection)
        end

        def add(name, object, locals, collection = nil)
          key = name&.delete_prefix("/")&.sub(%r{(\A|/)_}, "\1")
          @sites << Site.new(key: key, object: object, locals: locals, collection: collection)
        end

        def pairs(hash)
          return {} unless hash.respond_to?(:elements)

          hash.elements.grep(Prism::AssocNode).filter_map do |pair|
            next unless pair.key.is_a?(Prism::SymbolNode) || pair.key.is_a?(Prism::StringNode)

            value = pair.value
            [pair.key.unescaped, value.is_a?(Prism::ImplicitNode) ? value.value : value]
          end.to_h
        end
      end
      private_constant :RenderCalls
    end
  end
end
