# frozen_string_literal: true

require "prism"
require_relative "text_document"

module Ovallsp
  # The document as it would be once the line being typed is finished.
  #
  # `if order.` has no `end` yet and `each do` cut back to `each` has one
  # too many; either way Ruby's parser guesses where the classes around it
  # close, and every method below is somebody else's until the line is
  # done. What is missing is added at the end of that one line, so every
  # position before it, and every other line, is where it was.
  module UnfinishedLine
    CLOSERS = { "(" => ")", "[" => "]", "{" => "}" }.freeze
    # The name after a dot that has none yet.
    NAMELESS = "_"
    # A block or a body the line opens, or would open.
    ENDINGS = ["", " do", "; end", " {"].freeze

    module_function

    def finish(document)
      caret = document.last_edit_end
      return document if caret.nil? || parses?(document.text)

      text = document.text
      from = caret.zero? ? 0 : (text.rindex("\n", caret - 1) || -1) + 1
      to = text.index("\n", caret) || text.length
      added = missing_from(text[from...to])
      ENDINGS.each do |ending|
        finished = "#{text[0...to]}#{added}#{ending}#{text[to..]}"
        return with_text(document, finished) if parses?(finished)
      end
      document
    end

    def parses?(text) = Prism.parse_success?(text)

    def with_text(document, text)
      TextDocument.new(uri: document.uri, text: text, version: document.version, language_id: document.language_id,
                       buffer_id: document.buffer_id, last_edit_end: document.last_edit_end)
    end

    # What the line's own brackets, quotes and trailing dot still want.
    def missing_from(line)
      open = []
      quote = nil
      escaped = false
      line.each_char do |char|
        if escaped then escaped = false
        elsif quote
          char == "\\" ? escaped = true : (quote = nil if char == quote)
        elsif ['"', "'", "`"].include?(char) then quote = char
        elsif CLOSERS.key?(char) then open << CLOSERS[char]
        elsif char == open.last then open.pop
        end
      end
      name = quote.nil? && line.match?(/[\w)\]}"'?!]\s*&?\.\s*\z|::\s*\z/) ? NAMELESS : ""
      value = quote.nil? && line.match?(/(?:[=(,\[{+\-*\/<>|&!:]|\b(?:and|or|not|if|unless|while|until|return))\s*\z/) ? " nil" : ""
      "#{name}#{value}#{quote}#{open.reverse.join}"
    end
  end
end
