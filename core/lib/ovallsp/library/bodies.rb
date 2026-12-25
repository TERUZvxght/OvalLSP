# frozen_string_literal: true

require "prism"
require_relative "../index/source_location"
require_relative "../uri_util"

module Ovallsp
  module Library
    # The source of a gem's methods, read when a type is asked for. The
    # index keeps only what each method is called and where it is.
    class Bodies
      MAX_FILES = 256

      def initialize
        @files = {}
        @mutex = Mutex.new
      end

      # nil for a method with an empty body, and for a file that is gone.
      def fetch(uri, declaration)
        start = declaration.location[:start]
        @mutex.synchronize { bodies_in(uri) }[[start[:line], start[:character]]]
      end

      # A body with a `rescue` or `ensure` of its own is, to Prism, a `begin`
      # as wide as the whole method.
      def self.source_of(node)
        body = node.body
        return body&.slice unless body.is_a?(Prism::BeginNode) && body.begin_keyword_loc.nil? && body.end_keyword_loc

        parts = [body.statements, body.rescue_clause, body.else_clause, body.ensure_clause].compact
        from = parts.first.location.start_offset
        body.slice.byteslice(from - body.location.start_offset, body.end_keyword_loc.start_offset - from).rstrip
      end

      private

      def bodies_in(uri)
        found = @files.delete(uri) || read(uri)
        @files.shift while @files.size >= MAX_FILES
        @files[uri] = found
      end

      def read(uri)
        path = UriUtil.to_path(uri)
        text = File.read(path, encoding: Encoding::UTF_8)
        collector = Collector.new(text.split("\n", -1))
        Prism.parse(text).value.accept(collector)
        collector.bodies
      rescue SystemCallError
        {}
      end

      class Collector < Prism::Visitor
        attr_reader :bodies

        def initialize(lines)
          super()
          @lines = lines
          @bodies = {}
        end

        def visit_def_node(node)
          start = Index::SourceLocation.to_range(node.location, @lines)[:start]
          @bodies[[start[:line], start[:character]]] = Bodies.source_of(node) if node.body
          super
        end
      end
    end
  end
end
