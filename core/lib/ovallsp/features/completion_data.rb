# frozen_string_literal: true

require_relative "../types"

module Ovallsp
  module Features
    # What an item of a completion list carries to the editor and back, so
    # that what the one the user looks at names can be found again: small,
    # because every item carries it.
    module CompletionData
      module_function

      # `of` is the class of the engine's own that the receiver is: the class
      # object `Post`, or a relation of posts.
      def of_method(receiver, name)
        base = Types.base_nominal(receiver) and return { receiver: base.name, name: name }
        held = receiver.is_a?(Types::Generic) && receiver.type_arg
        held.is_a?(Types::Nominal) ? { of: receiver.name, receiver: held.name, name: name } : nil
      end

      # What was sent, or nil where that is not from here.
      def receiver(data)
        return nil unless data[:receiver].is_a?(String) && data[:name].is_a?(String)

        base = Types::Nominal.new(name: data[:receiver])
        Types::INTERNAL_GENERIC_NAMES.include?(data[:of]) ? Types::Generic.new(name: data[:of], type_arg: base) : base
      end
    end
  end
end
