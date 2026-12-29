# frozen_string_literal: true

require "did_you_mean"

module Ovallsp
  module CodeActions
    # The name a misspelling most likely stands for, by the rule Ruby's own
    # "Did you mean?" follows, or nil when nothing is that close.
    module Closest
      def self.to(written, names)
        DidYouMean::SpellChecker.new(dictionary: names - [written]).correct(written).first&.to_s
      end
    end
  end
end
