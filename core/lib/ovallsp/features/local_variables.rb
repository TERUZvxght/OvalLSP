# frozen_string_literal: true

require "prism"
require_relative "syntax_path"

module Ovallsp
  module Features
    # Every place a file binds or reads a local variable, with the scope
    # the variable belongs to.
    class LocalVariables < Prism::Visitor
      Occurrence = Data.define(:name, :scope, :location, :binding, :parameter)

      attr_reader :occurrences

      def self.of(root) = new.tap { |visitor| root.accept(visitor) }

      def initialize
        super
        @scopes = []
        @occurrences = []
      end

      # Where the variable at `offset` was first given a value.
      def binding_at(offset)
        here = at(offset)
        here && same(here).find(&:binding)
      end

      def at(offset)
        @occurrences.find { |found| found.location.start_offset <= offset && offset <= found.location.end_offset }
      end

      def same(occurrence)
        @occurrences.select { |other| other.name == occurrence.name && other.scope.equal?(occurrence.scope) }
                    .sort_by { |other| other.location.start_offset }
      end

      SyntaxPath::SCOPES.each do |type|
        define_method("visit_#{type.name.split("::").last.gsub(/(?<!\A)([A-Z])/, '_\1').downcase}") do |node|
          @scopes.push(node)
          visit_child_nodes(node)
        ensure
          @scopes.pop
        end
      end

      def visit_local_variable_read_node(node) = add(node, node.location, depth: node.depth)

      def visit_local_variable_target_node(node) = add(node, node.location, depth: node.depth, binding: true)

      %i[write or_write and_write operator_write].each do |kind|
        define_method(:"visit_local_variable_#{kind}_node") do |node|
          add(node, node.name_loc, depth: node.depth, binding: true)
          visit_child_nodes(node)
        end
      end

      %i[required_parameter block_local_variable].each do |kind|
        define_method(:"visit_#{kind}_node") { |node| add(node, node.location, binding: true, parameter: true) }
      end

      %i[optional_parameter rest_parameter keyword_rest_parameter block_parameter
         required_keyword_parameter optional_keyword_parameter].each do |kind|
        define_method(:"visit_#{kind}_node") do |node|
          add(node, node.name_loc, binding: true, parameter: true) if node.name
          visit_child_nodes(node)
        end
      end

      private

      def add(node, location, depth: 0, binding: false, parameter: false)
        scope = scope_at(depth)
        return unless scope && location

        # `by:` names `by`.
        location = location.copy(length: location.length - 1) if location.slice.end_with?(":")
        @occurrences << Occurrence.new(name: node.name, scope: scope, location: location, binding: binding,
                                       parameter: parameter)
      end

      def scope_at(depth) = @scopes[-1 - depth]
    end
  end
end
