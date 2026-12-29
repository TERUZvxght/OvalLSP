# frozen_string_literal: true

require_relative "../types"
require_relative "../index/symbol_id"

module Ovallsp
  module Inference
    # What is known about a method's parameters before its body is read.
    module ParameterTypes
      module_function

      # From the project's own signature for the method. Only one that
      # declares a single overload says which parameter is which.
      def declared(signatures, symbol_id, parameters)
        return {} unless signatures && symbol_id && parameters

        signature = signatures.method_signatures(symbol_id)
        return {} unless signature&.direct && signature.overloads.length == 1

        overload = signature.overloads.first
        named = positional_names(parameters).zip(overload.required_positionals + overload.optional_positionals)
        types = named.to_h { |name, type| [name, type] }
        types.merge!(overload.required_keywords, overload.optional_keywords)
        types.compact.reject { |name, type| name.nil? || !plain?(type) }
      end

      # From the arguments of one call.
      def passed(parameters, call)
        return {} if parameters.nil? || call.splat

        requireds = parameters.requireds
        posts = parameters.posts
        given = call.positionals
        optional_count = [given.length - requireds.length - posts.length, 0].max
        optionals = parameters.optionals.first(optional_count)
        trailing = given.last(posts.length) unless posts.empty?
        types = (requireds + optionals).zip(given).to_h { |node, type| [name_of(node), type] }
        posts.zip(trailing || []) { |node, type| types[name_of(node)] = type }
        parameters.keywords.each { |node| types[node.name] = call.keywords[node.name] }
        types.compact.reject { |name, _| name.nil? }
      end

      def positional_names(parameters)
        (parameters.requireds + parameters.optionals).map { |node| name_of(node) }
      end

      def name_of(node) = node.respond_to?(:name) ? node.name : nil

      # RBS's own vocabulary -- aliases, interfaces, type parameters -- is
      # not a type a variable in the program has.
      def plain?(type)
        case type
        when Types::Nominal then type.name.match?(/\A[A-Z]/)
        when Types::Generic then type.type_args.all? { |arg| plain?(arg) || arg.is_a?(Types::Unknown) }
        when Types::Union then type.members.all? { |member| plain?(member) }
        when Types::NIL then true
        else false
        end
      end
    end
  end
end
