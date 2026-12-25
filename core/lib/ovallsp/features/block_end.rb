# frozen_string_literal: true

require "prism"

module Ovallsp
  module Features
    # The `end` a line that opens something still needs, written when the
    # line is broken after it.
    module BlockEnd
      OPENERS = %i[KEYWORD_CLASS KEYWORD_MODULE KEYWORD_DEF KEYWORD_IF KEYWORD_UNLESS KEYWORD_CASE KEYWORD_WHILE
                   KEYWORD_UNTIL KEYWORD_FOR KEYWORD_BEGIN KEYWORD_DO KEYWORD_DO_LOOP
                   KEYWORD_DO_BLOCK KEYWORD_DO_LAMBDA].freeze

      module_function

      # `line` is the new line, counted from zero. Nil unless the line above
      # opens a construct and the file reads better with an `end` for it.
      def edit(source, line)
        lines = source.lines
        opening = lines[line - 1] if line.positive?
        return nil unless opening && opens?(source, line)

        ending = "#{opening[/\A[ \t]*/]}end"
        with = [*lines.first(line), "#{(lines[line] || "").chomp}\n", "#{ending}\n", *lines.drop(line + 1)].join
        return nil unless errors(with) < errors(source)

        placed(lines, line, ending)
      end

      # At the start of the line after, so that the cursor is not where the
      # text goes in; at the end of the file there is no such line.
      def placed(lines, line, ending)
        if lines[line].to_s.end_with?("\n")
          at = { line: line + 1, character: 0 }
          text = "#{ending}\n"
        else
          at = { line: line, character: lines[line].to_s.encode(Encoding::UTF_16LE).bytesize / 2 }
          text = "\n#{ending}"
        end
        { range: { start: at, end: at }, newText: text }
      end

      def errors(source) = Prism.parse(source).errors.length

      # Prism's tokens tell `if` the keyword from `x if y` the modifier, and
      # both from a word in a string.
      def opens?(source, line)
        Prism.lex(source).value.any? { |token, _| token.location.start_line == line && OPENERS.include?(token.type) }
      end
    end
  end
end
