# frozen_string_literal: true

require_relative "../types"

module Ovallsp
  module Inference
    # One method call with everything already evaluated: what resolution
    # needs to know, with no syntax tree in it. `positionals` stops at a
    # splat, which is what `splat` records -- the count is then unknown.
    # `original` is a call by the name an alias led to.
    Call = Struct.new(:name, :positionals, :keywords, :splat, :keyword_splat, :block, :implicit_self,
                      :literal_arguments, :original, keyword_init: true) do
      def self.simple(name, positionals = [], block: nil)
        new(name: name.to_sym, positionals: positionals, block: block)
      end

      def initialize(positionals: [], keywords: {}, splat: false, keyword_splat: false, implicit_self: false,
                     literal_arguments: [], **rest)
        super
      end

      def positional_count = splat ? nil : positionals.length
      def keyword_names = splat || keyword_splat ? nil : keywords.keys
      def bare? = positionals.empty? && keywords.empty? && !splat && !keyword_splat
    end

    # What a call's block does, asked by whoever resolves the call: given
    # the types the method yields, what does the block answer? Each kind of
    # block -- literal, `&:name`, `&method(:name)`, `&variable` -- is one of
    # these, so resolution never looks at which it was.
    class LiteralBlock
      def initialize(&evaluate)
        @evaluate = evaluate
        @result = nil
        @final_parameters = []
      end

      # The last evaluation wins, except that a block already evaluated with
      # real parameter types is not evaluated again without them.
      def call(parameter_types)
        return @result if @result && parameter_types.all?(Types::Unknown)
        return @result if @result && parameter_types == @parameter_types

        @parameter_types = parameter_types
        @result, @final_parameters = @evaluate.call(parameter_types)
        @result
      end

      def called? = !@result.nil?

      # The parameters' types once the body has run: `each_with_object({})`
      # answers what the block *did to* its memo, not what it was given.
      attr_reader :final_parameters
    end

    # One block handed to a method of each of several classes: what it is
    # given is whatever any of them yields, however many have been asked.
    class SharedBlock
      def initialize(block)
        @block = block
        @given = nil
      end

      def call(parameter_types)
        width = [parameter_types.length, @given.to_a.length].max
        @given = Array.new(width) do |index|
          Types.join([*(@given && [@given[index] || Types::UNKNOWN]), parameter_types[index] || Types::UNKNOWN])
        end
        @block.call(@given)
      end

      def called? = @block.called?
      def final_parameters = @block.final_parameters
    end

    class CallableBlock
      def initialize(&evaluate) = @evaluate = evaluate
      def call(parameter_types) = @evaluate.call(parameter_types)
      def called? = true
      def final_parameters = []
    end

    # What an analysis carries down the calls it follows: which methods are
    # already being analysed (recursion answers "nothing new" rather than
    # looping), how deep it is, and one step budget shared by all of them.
    class Trail
      MAX_DEPTH = 12

      attr_reader :in_progress, :depth, :budget, :dependencies, :status, :alone

      # `alone` is a method asked about on its own, from within a question
      # about others.
      def initialize(budget:, in_progress: [].freeze, depth: 0, max_depth: MAX_DEPTH, alone: false)
        @budget = budget
        @in_progress = in_progress
        @depth = depth
        @max_depth = max_depth
        @dependencies = Set.new
        @status = :complete
        @alone = alone
        @unsettled = false
      end

      # Whether asking from somewhere else could give a better answer.
      # What a method answers may be cut short and still be all there is.
      def unsettled? = @unsettled
      def unsettle = @unsettled = true

      def cut_short(status)
        unsettle
        @status = status unless @status == :timeout
      end

      # What the block's own part was cut short by, if anything.
      def apart
        before = @status
        @status = :complete
        yield
        @status
      ensure
        @status = before unless before == :complete
      end

      # Following a gem's method is a question of its own, with an
      # allowance of its own: however deep it goes, the code that called it
      # still gets read.
      def enter_library(symbol_id, steps:, depth:)
        Trail.new(budget: @budget.library.slice(steps), in_progress: [*@in_progress, symbol_id].freeze,
                  depth: @depth + 1, max_depth: [@max_depth, @depth + depth].min, alone: @alone)
      end

      def enter(symbol_id)
        Trail.new(budget: @budget, in_progress: [*@in_progress, symbol_id].freeze, depth: @depth + 1,
                  max_depth: @max_depth, alone: @alone)
      end

      def visiting?(symbol_id) = @in_progress.include?(symbol_id)
      def too_deep? = @depth >= @max_depth || @budget.spent?

      # Records that an answer leaned on another method's, and inherits
      # what cut that one short. An answer cut short is not kept, so what
      # it leaned on is recorded here too: nothing else remembers it.
      def depend_on(summary)
        unsettle unless summary.settled
        @dependencies << summary.symbol_id
        @dependencies.merge(summary.dependencies) unless summary.status == :complete
        case summary.status
        when :timeout then @status = :timeout
        when :recursive_widened then @status = :recursive_widened unless @status == :timeout
        end
      end
    end

    class BudgetExceeded < StandardError; end

    class Budget
      LIBRARY_STEPS = 20_000

      attr_reader :remaining

      def initialize(limit, library: nil)
        @remaining = limit
        @library = library
      end

      def step!
        @remaining -= 1
        raise BudgetExceeded if @remaining.negative?
      end

      def spent? = @remaining <= 0

      # What this whole evaluation may spend inside installed gems.
      def library = @library ||= Budget.new(LIBRARY_STEPS)

      # Part of what is left, taken from it.
      def slice(steps)
        steps = [steps, @remaining].min
        @remaining -= steps
        Budget.new(steps, library: self)
      end

      def give_back(steps) = @remaining += steps
    end
  end
end
