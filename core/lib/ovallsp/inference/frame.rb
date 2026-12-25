# frozen_string_literal: true

module Ovallsp
  module Inference
    # Where the code being evaluated stands: what `self` is, which names a
    # constant is looked up in, and -- inside a method -- what has been
    # returned, yielded and assigned so far.
    class Frame
      attr_reader :self_type, :nesting, :singleton_body, :variables, :method_name, :owner, :returns, :yields,
                  :variable_writes, :block_writes, :loops

      # `variables` answers what a class's instance and class variables are
      # when nothing here has assigned one yet. `singleton_body` is true
      # directly inside `class << self`, where a plain `def` defines on the
      # class.
      def initialize(self_type: nil, nesting: [], singleton_body: false, variables: nil, method_name: nil, owner: nil)
        @self_type = self_type
        @nesting = nesting
        @singleton_body = singleton_body
        @variables = variables
        @method_name = method_name
        @owner = owner
        @returns = []
        @yields = []
        @variable_writes = {}
        @block_writes = {}
        @loops = []
      end

      # The same place seen with another `self`, as `instance_eval` and
      # `define_method` do: what the block returns or assigns still belongs
      # to the enclosing method.
      def with_self(self_type)
        dup.tap { |frame| frame.instance_variable_set(:@self_type, self_type) }
      end

      # A lambda's `return` leaves the lambda, not the method around it.
      def isolated
        dup.tap { |frame| frame.instance_variable_set(:@returns, []) }
      end

      # A block written directly in a class body -- `define_method`, a
      # callback, `included do` -- may run on an instance or on the class,
      # so what it assigns is kept apart from the body's own assignments.
      def record_write(name, type)
        writes = @method_name.nil? && @loops.any? ? @block_writes : @variable_writes
        (writes[name] ||= []) << type
      end
    end
  end
end
