# frozen_string_literal: true

require "prism"
require_relative "../types"

module Ovallsp
  module Types
    # The Prism nodes whose type Ruby settles outright, and what it is.
    #
    # One table, because two evaluators read it and they kept drifting
    # apart. `LocalInferencer#eval_type` answers "what is this expression"
    # for hover and completion; `Semantic::MethodAnalyzer#eval_node`
    # answers "what does this method return" for every *caller* of it.
    # A literal missing from the second means a method ending in one
    # returns Unknown, so hovering the local it was assigned to answers an
    # empty popup — the same expression typed correctly on one line and
    # not on the next.
    #
    # It has happened twice. 0.2.1 added `Range` and `Regexp` to both,
    # then added `Lambda`, `!`, `&&` and `||` to the inferencer alone, and
    # the review after that found `def m; nil || "x"; end` losing its
    # type. `#covered?` is what stops a third round finding a third one:
    # the table is the list, and a spec asserts both evaluators answer for
    # every entry in it.
    #
    # Only what needs no lookup at all. A container's element type, a
    # method call's return type and anything reached through the index
    # belong to their own evaluator, which is why they are not here.
    module LiteralTypes
      module_function

      # Nodes whose class alone gives the answer.
      def table
        @table ||= {
          Prism::IntegerNode => Types.core("Integer"),
          Prism::FloatNode => Types.core("Float"),
          Prism::RationalNode => Types.core("Rational"),
          Prism::StringNode => Types.core("String"),
          Prism::InterpolatedStringNode => Types.core("String"),
          Prism::XStringNode => Types.core("String"),
          Prism::InterpolatedXStringNode => Types.core("String"),
          Prism::SourceFileNode => Types.core("String"),
          Prism::SourceLineNode => Types.core("Integer"),
          Prism::ImaginaryNode => Types.core("Complex"),
          Prism::SymbolNode => Types.core("Symbol"),
          Prism::InterpolatedSymbolNode => Types.core("Symbol"),
          Prism::RangeNode => Types.core("Range"),
          Prism::RegularExpressionNode => Types.core("Regexp"),
          Prism::InterpolatedRegularExpressionNode => Types.core("Regexp"),
          Prism::LambdaNode => Types.core("Proc"),
          Prism::TrueNode => Nominal.new(name: "Boolean"),
          Prism::FalseNode => Nominal.new(name: "Boolean")
        }.freeze
      end

      def for_node(node) = table[node.class]

      # `!x` is a call rather than a literal, and its class is settled
      # whatever `x` is — one of the few calls that needs no lookup. Both
      # evaluators have to ask this separately because both reach
      # `CallNode` before they reach the table.
      def negation?(node) = node.is_a?(Prism::CallNode) && node.name == :!

      NEGATION_TYPE = Nominal.new(name: "Boolean")

      # `a && b` and `a || b` each return one of their two operands, and
      # *which* one depends on whether the left is truthy — so neither is
      # a plain union of the two.
      #
      # `a || b` yields the left only when it is truthy, which is what
      # makes `name || "anonymous"` a String rather than a `String | nil`
      # and is the idiom worth having the case for at all.
      #
      # `a && b` is the mirror and was written as a plain union first,
      # which claims a type the expression can never have: `"str" && 5`
      # is never a String. It yields the left only when the left is
      # *falsy*, so an instance of a class — always truthy — drops out
      # entirely, a `nil` left is the whole answer, and anything else
      # contributes the nil it might have been.
      def boolean_operator(node, left, right)
        node.is_a?(Prism::OrNode) ? or_type(left, right) : and_type(left, right)
      end

      def or_type(left, right)
        return right if left == Types::NIL
        # An instance of a class is always truthy, so `||` never reaches
        # its right side -- the mirror of the rule `#and_type` applies,
        # which this was missing: `1 || "b"` answered `Integer | String`
        # where Ruby guarantees `Integer`.
        return left if always_truthy?(left)

        Types.normalize_union([Types.remove_nil(left), right])
      end

      # A falsy left contributes what it *is* when falsy, and only `nil`
      # and `false` are falsy. So a `Boolean` left contributes `Boolean`,
      # not `nil` -- `true && false` was answered `Boolean | nil`, and
      # `true && 5` `Integer | nil`, neither of which the expression can
      # ever be. Anything else this engine cannot rule out being nil
      # contributes the nil it might have been.
      def and_type(left, right)
        return left if left == Types::NIL
        return Types.normalize_union([right, left]) if left.is_a?(Nominal) && left.name == "Boolean"
        return right if always_truthy?(left)

        Types.normalize_union([right, Types::NIL])
      end

      # An instance of a class is truthy, and so is a container over one:
      # `Types.base_nominal` is the function that already answers "is this
      # a class instance", and asking `is_a?(Nominal)` instead missed
      # every `Generic` -- so `items || []` rendered
      # `Array[Integer] | Array[Unknown]`, a union of a container with
      # itself, which reads as an engine defect even to someone who does
      # not know it is one.
      def always_truthy?(type)
        base = Types.base_nominal(type)
        !base.nil? && base.name != "Boolean"
      end
    end
  end
end
