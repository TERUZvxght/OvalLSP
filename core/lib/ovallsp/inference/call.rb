# frozen_string_literal: true

require_relative "../types"
require_relative "../semantic/circle"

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
    # being read, how deep it is, what it has leaned on, and what it may
    # spend.
    class Trail
      MAX_DEPTH = 30

      attr_reader :depth, :call_depth, :library_depth, :budget, :circle, :status,
                  :dependencies, :assigned_only, :seen, :lowest

      def initialize(budget:, in_progress: [].freeze, depth: 0, call_depth: 0, library_depth: 0,
                     max_depth: MAX_DEPTH, circle: Semantic::Circle.new)
        @budget = budget
        @in_progress = in_progress
        @depth = depth
        @call_depth = call_depth
        @library_depth = library_depth
        @max_depth = max_depth
        @circle = circle
        @dependencies = Set.new
        @assigned_only = Set.new
        @seen = {}
        @lowest = nil
        @clipped = false
        @status = :complete
      end

      def cut_short(status)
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

      # Reading a method, once for everybody who asks: what it finds has
      # nothing to do with who was first, so its calls are followed as far
      # as if it had been asked about on its own.
      def enter(symbol_id)
        into(symbol_id, budget: @budget.followed, call_depth: 0, library_depth: 0)
      end

      # Following a gem's method has an allowance of its own: however deep
      # it goes, the code that called it still gets read.
      def enter_library(symbol_id, steps:)
        into(symbol_id, budget: @budget.library.slice(steps), call_depth: 0, library_depth: @library_depth + 1)
      end

      # Reading a method again for the arguments of one call.
      def enter_call(symbol_id)
        into([:call, symbol_id], budget: @budget.brief? ? @budget.followed : @budget,
                                call_depth: @call_depth + 1, library_depth: @library_depth)
      end

      # Where the method being read stands among those that are.
      def position = @in_progress.length - 1
      def position_of(symbol_id) = @in_progress.index(symbol_id)
      # The first of the methods being read, which waits for all the others.
      def outermost = @in_progress.index { |entry| !entry.is_a?(Array) }
      def too_deep? = @depth >= @max_depth

      # Read before it was known, `version` of it.
      def lean_on(symbol_id, at, version)
        @seen[symbol_id] = version
        reach(at)
      end

      def reach(at)
        @lowest = [@lowest, at].compact.min if at
      end

      def unfinished? = !@lowest.nil? && @lowest < position

      # Whether the calls it follows were too many to follow all of.
      def clipped? = @clipped
      def clip = @clipped = true

      # Records that an answer leaned on another method's -- on nothing but
      # what it assigns, where that is so.
      def depend_on(summary, assigned_only: false)
        id = summary.symbol_id
        if assigned_only
          @assigned_only << id unless @dependencies.include?(id)
        else
          @assigned_only.delete(id)
        end
        @dependencies << id
        cut_short(:timeout) if summary.status == :timeout
      end

      # What a call read again for its arguments leaned on, its caller did.
      def absorb(dependencies, assigned_only, seen, lowest)
        assigned_only.each { |id| @assigned_only << id unless @dependencies.include?(id) }
        @assigned_only.subtract(dependencies - assigned_only)
        @dependencies.merge(dependencies)
        @seen.merge!(seen)
        reach(lowest)
      end

      private

      def into(entry, budget:, call_depth:, library_depth:)
        Trail.new(budget: budget, in_progress: [*@in_progress, entry].freeze, depth: @depth + 1, call_depth: call_depth,
                  library_depth: library_depth, max_depth: @max_depth, circle: @circle)
      end
    end

    class BudgetExceeded < StandardError; end

    class Budget
      LIBRARY_STEPS = 20_000
      # What reading the workspace's own methods for one question may cost.
      # Each is read for good, so the next question starts where this ended.
      FOLLOWED_STEPS = 100_000

      attr_reader :remaining

      def initialize(limit, library: nil, followed: nil)
        @remaining = limit
        @library = library
        @followed = followed
      end

      # What several evaluations share where following the workspace's
      # methods is to cost less than usual, and the gems' less still.
      def self.brief(steps)
        library = LibraryBudget.new(steps / 2, brief: true)
        { library: library, followed: Followed.new(steps, library: library) }
      end

      def step!
        Interruption.step
        @remaining -= 1
        return unless @remaining.negative?

        fall_short
        raise BudgetExceeded
      end

      # Asked before something is left unread for it.
      def spent?
        return false if @remaining.positive?

        fall_short
        true
      end

      # Whether less is allowed for what is followed than usual.
      def brief? = library.brief?

      # Whether what is found from here on may be less than there is, only
      # because less was allowed for it than usual. It is an answer for
      # whoever is waiting, and nobody else's.
      def provisional? = library.provisional?

      # What this whole evaluation may spend inside installed gems.
      def library = @library ||= LibraryBudget.new(LIBRARY_STEPS)

      def followed = @followed ||= Followed.new(FOLLOWED_STEPS, library: library)

      # Part of what is left, taken from it.
      def slice(steps)
        fall_short if steps > @remaining
        steps = [steps, @remaining].min
        @remaining -= steps
        Slice.new(steps, library: self)
      end

      def give_back(steps) = @remaining += steps

      private

      def fall_short = library.short!
    end

    # Everything one evaluation spends shares this one.
    class LibraryBudget < Budget
      def initialize(limit, brief: false)
        super(limit)
        @brief = brief
        @short = false
      end

      def library = self
      def short! = @short = true
      def brief? = @brief
      def provisional? = @brief && @short
    end

    # What is already being followed is paid for out of the same allowance.
    class Followed < Budget
      def followed = self
    end

    # What one of a gem's methods may cost, however much there is: one that
    # costs more is never read whole.
    class Slice < Followed
      private

      def fall_short = nil
    end
  end
end
