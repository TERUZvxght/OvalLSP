# frozen_string_literal: true

require "prism"

module Ovallsp
  module Index
    # The methods a call names without writing them as calls:
    # `before_action :authenticate`, `private :save`, `send(:go)`.
    module NamedMethods
      SENDERS = %i[send public_send __send__ method public_method respond_to? try try!].freeze
      # The options of a class body's macros that name methods. Any other
      # may hold a word of the macro's own, like `dependent: :destroy`.
      OPTIONS = %w[if unless with to only except].freeze
      CONSTANT_READERS = %i[const_get const_defined? const_source_location remove_const].freeze
      ON_THE_CLASS = %i[private_class_method public_class_method].freeze

      module_function

      # The one a sender is given, on whatever it is sent to.
      def sent(call)
        first = call.arguments&.arguments&.first
        first if SENDERS.include?(call.name) && name?(first)
      end

      # The constant a reader of them is given.
      def constant(call)
        first = call.arguments&.arguments&.first
        first if CONSTANT_READERS.include?(call.name) && name?(first)
      end

      # The ones a macro in a class body is given. What `alias_method` is
      # given first is the name it makes.
      def in_class_body(call)
        given = call.arguments&.arguments || []
        given = given.drop(1) if call.name == :alias_method
        given.flat_map { |argument| argument.is_a?(Prism::KeywordHashNode) ? options(argument) : names(argument) }
      end

      def options(hash)
        hash.elements.grep(Prism::AssocNode)
            .select { |pair| pair.key.is_a?(Prism::SymbolNode) && OPTIONS.include?(pair.key.unescaped) }
            .flat_map { |pair| names(pair.value) }
      end

      def names(node)
        (node.is_a?(Prism::ArrayNode) ? node.elements : [node]).select { |element| name?(element) }
      end

      def name?(node) = node.is_a?(Prism::SymbolNode) && !node.value_loc.nil?
    end
  end
end
