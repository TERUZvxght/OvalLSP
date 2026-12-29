# frozen_string_literal: true

module Ovallsp
  module Diagnostics
    # What each check is worth reporting as. Anything may be set to any
    # severity, a check that is off by default included.
    # No setters or caller-owned maps: a calculation keeps this snapshot
    # even when the server replaces its current configuration.
    class Configuration
      MODES = %i[safe standard strict].freeze
      DEFAULT_SEVERITIES = {
        "syntax-error" => :error,
        "unknown-method" => :warning,
        "unknown-route-helper" => :warning,
        "argument-count" => :warning,
        "argument-type" => :warning,
        "private-method" => :warning,
        "undefined-name" => :warning,
        "unresolved-constant" => :warning,
        "unassigned-ivar" => :warning,
        # Ruby code leaves most of these unchecked on purpose, so it is for
        # whoever wants to be told.
        "possible-nil" => :none
      }.freeze
      SEVERITY_NAMES = {
        "error" => :error, "warning" => :warning, "information" => :information,
        "hint" => :hint, "none" => :none
      }.freeze

      attr_reader :mode, :severities

      def initialize(mode: :safe, severities: {})
        raise ArgumentError, "unknown mode: #{mode.inspect}" unless MODES.include?(mode)

        normalized = {}
        if severities.is_a?(Hash)
          severities.each do |code, value|
            code = code.to_s
            severity = SEVERITY_NAMES[value]
            next unless DEFAULT_SEVERITIES.key?(code) && severity

            normalized[code] = severity
          end
        end
        @mode = mode
        @severities = normalized.freeze
        freeze
      end

      def ==(other)
        other.is_a?(Configuration) && mode == other.mode && severities == other.severities
      end

      # Whether possibly-nil receivers are worth looking for.
      def nil_checked?
        severities.fetch("possible-nil") { mode == :strict ? :warning : DEFAULT_SEVERITIES["possible-nil"] } != :none
      end

      def apply(findings, budget: nil)
        visible = findings.filter_map do |finding|
          severity = severities.fetch(finding.code, finding.severity)
          next if severity == :none

          severity == finding.severity ? finding : finding.with(severity: severity)
        end
        budget ? visible.first(budget) : visible
      end
    end
  end
end
