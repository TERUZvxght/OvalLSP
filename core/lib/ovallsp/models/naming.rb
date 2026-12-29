# frozen_string_literal: true

module Ovallsp
  module Models
    # Rails' names for things: the class a table or an association stands
    # for, and the table a class is stored in. The rules are the ones
    # Active Support ships, for the words they cover.
    module Naming
      UNCOUNTABLE = %w[equipment information rice money species series fish sheep jeans police news metadata data].freeze
      IRREGULAR = { "person" => "people", "man" => "men", "child" => "children", "sex" => "sexes", "move" => "moves",
                    "zombie" => "zombies", "datum" => "data", "foot" => "feet", "goose" => "geese",
                    "tooth" => "teeth" }.freeze
      SINGULAR = [
        [/(database)s\z/, '\1'], [/(quiz)zes\z/, '\1'], [/(matr)ices\z/, '\1ix'], [/(vert|ind)ices\z/, '\1ex'],
        [/\A(ox)en/, '\1'], [/(alias|status)(es)?\z/, '\1'], [/(octop|vir)(us|i)\z/, '\1us'], [/\A(a)x[ie]s\z/, '\1xis'],
        [/(cris|test)(is|es)\z/, '\1is'], [/(shoe)s\z/, '\1'], [/(o)es\z/, '\1'], [/(bus)(es)?\z/, '\1'],
        [/\A(m|l)ice\z/, '\1ouse'], [/(x|ch|ss|sh)es\z/, '\1'], [/(m)ovies\z/, '\1ovie'], [/(s)eries\z/, '\1eries'],
        [/([^aeiouy]|qu)ies\z/, '\1y'], [/([lr])ves\z/, '\1f'], [/(tive)s\z/, '\1'], [/(hive)s\z/, '\1'],
        [/([^f])ves\z/, '\1fe'], [/(\A|_)analy(sis|ses)\z/, '\1analysis'],
        [/((a)naly|(b)a|(d)iagno|(p)arenthe|(p)rogno|(s)ynop|(t)he)(sis|ses)\z/, '\1sis'],
        [/([ti])a\z/, '\1um'], [/(n)ews\z/, '\1ews'], [/(ss)\z/, '\1'], [/s\z/, ""]
      ].freeze
      PLURAL = [
        [/(quiz)\z/, '\1zes'], [/\A(oxen)\z/, '\1'], [/\A(ox)\z/, '\1en'], [/\A(m|l)ice\z/, '\1ice'],
        [/\A(m|l)ouse\z/, '\1ice'], [/(matr|vert|ind)(?:ix|ex)\z/, '\1ices'], [/(x|ch|ss|sh)\z/, '\1es'],
        [/([^aeiouy]|qu)y\z/, '\1ies'], [/(hive)\z/, '\1s'], [/(?:([^f])fe|([lr])f)\z/, '\1\2ves'], [/sis\z/, "ses"],
        [/([ti])a\z/, '\1a'], [/([ti])um\z/, '\1a'], [/(buffal|tomat)o\z/, '\1oes'], [/(bu)s\z/, '\1ses'],
        [/(alias|status)\z/, '\1es'], [/(octop|vir)us\z/, '\1i'], [/\A(ax|test)is\z/, '\1es'], [/s\z/, "s"], [/\z/, "s"]
      ].freeze

      module_function

      def class_name(name, plural: false)
        word = plural ? last_word(name) { |last| singular(last) } : name
        word.split("/").map { |part| part.split("_").map { |segment| segment.sub(/\A./, &:upcase) }.join }.join("::")
      end

      # `Admin::LineItem` is stored in `line_items`.
      def table_name(class_name)
        pluralized(underscore(class_name.split("::").last))
      end

      def underscore(name)
        name.gsub(/([A-Z\d]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
      end

      def singular(word) = inflect(word, IRREGULAR.invert, SINGULAR)
      def plural(word) = inflect(word, IRREGULAR, PLURAL)

      def inflect(word, irregular, rules)
        return word if word.empty? || UNCOUNTABLE.include?(word)
        return irregular[word] if irregular.key?(word)

        pattern, replacement = rules.find { |rule, _| word.match?(rule) }
        pattern ? word.sub(pattern, replacement) : word
      end

      def pluralized(name) = last_word(name) { |last| plural(last) }

      def last_word(name)
        *front, last = name.split("_")
        [*front, yield(last.to_s)].join("_")
      end
    end
  end
end
