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

    # The class or module of this name that every Ruby running has loaded:
    # its own, or one of RubyGems'. nil for any other, which is not looked
    # up any further than what is already there.
    def loaded(name)
      found = name.to_s.delete_prefix("::").split("::").reduce(Object) do |scope, part|
        return nil if scope.autoload?(part) || !scope.const_defined?(part, false)

        scope.const_get(part, false).then { |value| value.is_a?(Module) ? value : (return nil) }
      end
      found if defines?(name) || found == Gem || found.name.to_s.start_with?("Gem::")
    rescue NameError
      nil
    end

    def method?(name, method, singleton:, public_only: false)
      owner = loaded(name)
      return false unless owner
      return owner.public_method_defined?(method) if public_only

      singleton ? owner.respond_to?(method, true) : owner.method_defined?(method) || owner.private_method_defined?(method)
    end
  end
end
