# frozen_string_literal: true

module Ovallsp
  # Raised through work nobody is waiting for when somebody asks for
  # something else. Not a StandardError: what recovers from a failure would
  # take it for one, and go on.
  class Interrupted < Exception; end # rubocop:disable Lint/InheritException

  # Long work that gives way: `Interruption.when(-> { input_waiting? }) { ... }`
  # is left by `Interrupted` at the next step after the question is answered
  # yes.
  module Interruption
    KEY = :ovallsp_interruption
    # Asking costs more than a step does.
    STEPS_BETWEEN = 200

    Watch = Struct.new(:asked, :steps)

    def self.when(asked)
      before = Thread.current[KEY]
      Thread.current[KEY] = Watch.new(asked, 0)
      yield
    ensure
      Thread.current[KEY] = before
    end

    def self.step
      watch = Thread.current[KEY] or return
      watch.steps += 1
      raise Interrupted if (watch.steps % STEPS_BETWEEN).zero? && watch.asked.call
    end
  end
end
