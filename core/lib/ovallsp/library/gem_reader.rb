# frozen_string_literal: true

require_relative "../interpreter"
require_relative "../text_document"
require_relative "../parser_service"
require_relative "../uri_util"

module Ovallsp
  module Library
    # What a gem declares: one summary for each of its files, without the
    # parts only a file somebody edits needs.
    module GemReader
      CODE_DIRECTORIES = %w[lib app].freeze

      # Files a generator copies into an application, which are not part of
      # the gem's own code, and tests a gem ships beside it.
      SKIPPED = %r{/(?:templates|spec|test|tests|fixtures)/}

      MAX_FILE_BYTES = 1_000_000

      # A constant's value says what it is; a table of a thousand rows says
      # nothing more than its first line.
      MAX_VALUE_BYTES = 200

      module_function

      def files(path)
        CODE_DIRECTORIES.flat_map { |directory| Dir.glob(File.join(path, directory, "**", "*.rb")) }
                        .reject { |file| file.delete_prefix(path).match?(SKIPPED) }.sort
      end

      def read(path, parser: ParserService.new)
        summaries = files(path).map { |file| summarize(file, parser) }
        unread = summaries.include?(nil)
        summaries.compact!
        unread || native?(path) ? summaries.map { |summary| opened(summary) } : summaries
      end

      # A gem part of which is compiled: its classes have methods no Ruby
      # file shows.
      def native?(path)
        Dir.glob(File.join(path, "ext", "**", "extconf.rb")).any? ||
          Dir.glob(File.join(path, "lib", "**", "*.{so,bundle,dll,jar}")).any?
      end

      def opened(summary)
        names = summary.declarations.select { |declaration| %i[class module].include?(declaration.symbol_id.kind) }
                       .map { |declaration| Index::SymbolId.bare_name(declaration.symbol_id.name) }
                       .reject { |name| rubys_own?(name) }
        summary.with(open_surface_owners: summary.open_surface_owners +
                                          names.uniq.flat_map { |name| [[name, :instance], [name, :singleton]] })
      end

      # A class of the interpreter's has no file it was defined in. The gem
      # reopening one says nothing about the rest of it.
      def rubys_own?(name) = Interpreter.defines?(name)

      # nil for a file that cannot be read, which may have held anything.
      def summarize(file, parser)
        return nil if File.size(file) > MAX_FILE_BYTES

        text = File.read(file, encoding: Encoding::UTF_8)
        return nil unless text.valid_encoding?

        document = TextDocument.new(uri: UriUtil.from_path(file), text: text, version: nil, language_id: "ruby")
        slim(parser.summarize(document))
      rescue StandardError
        nil
      end

      def slim(summary)
        summary.with(
          source: :library, diagnostics: [], reference_candidates: [], requires: [], macro_call_ranges: [], pattern_bound_names: [],
          declarations: summary.declarations.map { |declaration| slim_declaration(declaration) }
        )
      end

      def slim_declaration(declaration)
        value = declaration.body_source
        kept = declaration.symbol_id.kind == :constant && value && value.bytesize <= MAX_VALUE_BYTES
        kept ? declaration : declaration.with(body_source: nil)
      end
    end
  end
end
