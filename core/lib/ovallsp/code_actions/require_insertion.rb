# frozen_string_literal: true

require "prism"

module Ovallsp
  module CodeActions
    # The one text edit that adds `require "<path>"` to a document: into the
    # requires the file starts with, in alphabetical order, or after the
    # shebang and magic comments; in the document's own line ending.
    module RequireInsertion
      MAGIC_COMMENT = /\A#\s*(?:frozen_string_literal|encoding|coding|warn_indent|shareable_constant_value)\s*:/
      EMACS_MAGIC_COMMENT = /\A#.*-\*-.*-\*-/

      module_function

      def build(source_text, require_path)
        eol = source_text.include?("\r\n") ? "\r\n" : "\n"
        lines = source_text.lines.map(&:chomp)
        text = %(require "#{require_path}")
        group = first_group(source_text)
        return at(group_line(group, require_path), text + eol) unless group.empty?

        line = header_length(lines)
        # The file ends without a line break, in its header.
        return at(line - 1, eol + text, lines.last.encode("UTF-16LE").bytesize / 2) if line == lines.length && line.positive? && !source_text.end_with?("\n")
        return at(line, text + eol) unless line.positive? && lines[line] == ""

        at(line + 1, text + eol + (lines[line + 1].to_s.empty? ? "" : eol))
      end

      # The requires on consecutive lines the program begins with, each alone
      # on its line, as `[line, path]`.
      def first_group(source_text)
        statements = Prism.parse(source_text).value.statements.body
        requires = statements.each_with_index.take_while do |node, index|
          path(node) && (statements[index + 1].nil? || statements[index + 1].location.start_line > node.location.end_line)
        end
        requires.map { |node, _| [node.location.start_line - 1, path(node)] }
                .slice_when { |(before, _), (after, _)| after != before + 1 }.first || []
      end

      def path(node)
        return unless node.is_a?(Prism::CallNode) && node.name == :require && node.receiver.nil?

        argument = node.arguments&.arguments&.first
        argument.unescaped if argument.is_a?(Prism::StringNode)
      end

      def group_line(group, require_path)
        following = group.find { |_, path| require_path < path }
        following ? following.first : group.last.first + 1
      end

      def header_length(lines)
        line = lines.first.to_s.start_with?("#!") ? 1 : 0
        line += 1 while lines[line]&.match?(MAGIC_COMMENT) || lines[line]&.match?(EMACS_MAGIC_COMMENT)
        line
      end

      def at(line, new_text, character = 0)
        position = { line: line, character: character }
        { range: { start: position, end: position.dup }, new_text: new_text }
      end
    end
  end
end
