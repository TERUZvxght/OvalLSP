# frozen_string_literal: true

module Ovallsp
  # What the Ruby running this server has of its own, whichever project is
  # open: the constants no file defines.
  module Interpreter
    module_function

    # Only a name under one of Ruby's own is looked up any further, because
    # looking a library's up may run the library's code to load it.
    def defines?(name)
      parts = name.to_s.delete_prefix("::").split("::")
      return false if parts.empty? || Object.autoload?(parts.first)

      parts.each_index.all? { |last| Object.const_source_location(parts[0..last].join("::")).then { |at| at && own?(at) } }
    rescue NameError
      false
    end

    # `RubyVM::InstructionSequence` is said to come from a `<main>`.
    def own?(location) = location.empty? || location.first.start_with?("<")

    def method?(name, method, singleton:)
      return false unless defines?(name)

      owner = Object.const_get(name)
      return false unless owner.is_a?(Module)

      singleton ? owner.respond_to?(method, true) : owner.method_defined?(method) || owner.private_method_defined?(method)
    end
  end
end
