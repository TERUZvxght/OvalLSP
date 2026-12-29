# frozen_string_literal: true

module Ovallsp
  # What one question may fail with and cost only its own answer. Running
  # out of stack is an `Exception` in Ruby rather than a `StandardError`,
  # so a plain `rescue` lets one odd program end the whole session.
  FAILURES = [StandardError, SystemStackError].freeze
end
