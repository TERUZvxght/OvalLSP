# frozen_string_literal: true

require_relative "guesses"

module Ovallsp
  module Inference
    # The indexes and registries an evaluation reads. Every one but the
    # first two may be nil: a caller with no workspace still gets an answer
    # about the expression in front of it.
    Services = Data.define(:model_registry, :generic_rules, :method_resolver, :method_analyzer, :signatures,
                           :observation_store, :workspace_index, :hierarchy_index, :guesses) do
      def initialize(model_registry:, generic_rules:, method_resolver: nil, method_analyzer: nil, signatures: nil,
                     observation_store: nil, workspace_index: nil, hierarchy_index: nil, guesses: nil)
        super
      end

      # The same, for an inference that may guess what nothing says.
      def guessing = with(guesses: Guesses.new(self))

      # Changes whenever an answer derived from any of them could.
      def generation
        [model_registry, signatures, observation_store, workspace_index, hierarchy_index].map { |s| s&.generation } <<
          method_analyzer&.epoch
      end
    end
  end
end
