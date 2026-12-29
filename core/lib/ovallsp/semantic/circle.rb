# frozen_string_literal: true

require_relative "../types"

module Ovallsp
  module Semantic
    # The methods one question has met that lean on each other, and what
    # each was last found to answer.
    #
    # `a` calls `b`, `b` calls `a`: whichever is asked about first, the
    # other is read before it is known. What was read that way is held here
    # rather than kept, and once the first of them is done, every one whose
    # answer rested on something since found to be different is read again,
    # until none is. Then all of them are kept at once.
    class Circle
      # One that never comes to rest -- a list of lists of lists -- is given
      # up on, and says that part of what it answers is unknown. At four,
      # whether that befell some of a circle of 350 went by which file had
      # been opened first.
      READINGS = 6

      Held = Struct.new(:summary, :lowest, :version, :seen, :readings, :fixed)

      attr_reader :calls

      def initialize
        @held = {}
        @calls = {}
        @left_out = {}
      end

      def [](symbol_id) = @held[symbol_id]
      def size = @held.size
      def since(mark) = @held.keys.drop(mark)

      # Zero while nothing has been found out.
      def version(symbol_id)
        held = @held[symbol_id]
        return held.version if held

        @left_out.key?(symbol_id) ? 0 : 1
      end

      # `lowest` is how far up the calls being followed its answer rests on
      # something unfinished; `seen`, the version of each it was read with.
      def hold(summary, lowest:, seen: {}, fixed: false)
        summary = summary.bounded unless fixed
        id = summary.symbol_id
        held = @held[id]
        return @held[id] = Held.new(summary, lowest, 1, seen, 1, fixed) unless held

        held.version += 1 unless held.summary.same_answer?(summary)
        held.readings += 1
        # It came to nothing before anybody told it what it was waiting for.
        endless = held.summary.status == :recursive_widened && summary.status == :complete
        held.summary = endless ? summary.with(status: :recursive_widened, confidence: :low) : summary
        held.seen = seen
        held.lowest = [held.lowest, lowest].min
      end

      # Whoever met them is unfinished for as long as any of them is.
      def level(mark)
        ids = since(mark)
        lowest = ids.map { |id| @held[id].lowest }.min
        ids.each { |id| @held[id].lowest = lowest }
      end

      def give_up_on(symbol_id)
        held = @held[symbol_id]
        summary = held.summary.widened
        held.version += 1 unless held.summary.same_answer?(summary)
        held.summary = summary
        held.fixed = true
      end

      # Whether any answer was still open; none is afterwards.
      def conclude(mark)
        since(mark).count do |id|
          held = @held[id]
          concluded = held.summary.concluded
          next if held.summary.same_answer?(concluded)

          held.summary = concluded.with(status: :recursive_widened, confidence: :low)
          held.version += 1
        end.positive?
      end

      def current?(seen) = seen.all? { |id, version| version(id) == version }

      def out_of_date(mark) = since(mark).select { |id| !@held[id].fixed && !current?(@held[id].seen) }

      # Too many calls down to be read from there.
      def leave_out(symbol_id) = @left_out[symbol_id] = true
      def left_out = @left_out.keys
      def take_up(symbol_id) = @left_out.delete(symbol_id)

      def release(mark) = since(mark).map { |id| @held.delete(id).summary }
      def drop(symbol_id) = @held.delete(symbol_id)
    end
  end
end
