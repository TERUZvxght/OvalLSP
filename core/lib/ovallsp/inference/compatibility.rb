# frozen_string_literal: true

require_relative "../types"

module Ovallsp
  module Inference
    # Whether a value of one type can be passed where another is declared,
    # and what a declared type's parameters stand for once it has been.
    # Three answers, because a caller that reports a mistake may act only on
    # a certain :no and one that picks an overload only on a certain :yes.
    class Compatibility
      # `tolerant` is for whoever reports a mistake: what Ruby code passes
      # anyway, and a declaration is narrower than, is then a :maybe. Which
      # overload was meant is a question about the declaration as written.
      def initialize(classes:, signatures:, tolerant: false)
        @tolerant = tolerant
        @classes = classes
        @signatures = signatures
      end

      # Each argument beside the type declared for its position.
      def pair(overload, actuals)
        required = overload.required_positionals
        trailing = overload.trailing_positionals
        optional_count = [actuals.length - required.length - trailing.length, 0].max
        optionals = overload.optional_positionals.first(optional_count)
        rest_count = optional_count - optionals.length
        declared = required + optionals + Array.new(rest_count, overload.rest_positional) + trailing
        actuals.each_with_index.filter_map { |actual, index| [declared[index], actual] if declared[index] }
      end

      def accepts?(overload, call, bindings)
        verdicts = pair(overload, call.positionals).map { |declared, actual| assignable?(declared, actual, bindings) }
        call.keywords.each do |name, actual|
          declared = overload.required_keywords[name] || overload.optional_keywords[name]
          verdicts << assignable?(declared, actual, bindings) if declared
        end
        every(verdicts)
      end

      def assignable?(declared, actual, bindings = {})
        case declared
        when Types::Unknown then :yes
        when Types::TypeParameter
          bound = bindings[declared.name]
          bound && !Types.uncertain?(bound) ? assignable?(bound, actual) : :yes
        when Types::Union
          member_verdicts = declared.members.map { |member| assignable?(member, actual, bindings) }
          return some(member_verdicts) unless actual.is_a?(Types::Union)

          every(actual.members.map { |member| some(declared.members.map { |d| assignable?(d, member, bindings) }) })
        else assignable_to_one(declared, actual, bindings)
        end
      end

      # Extends `bindings` with what `declared`'s parameters must be for
      # `actual` to have been passed.
      def unify(declared, actual, bindings)
        case declared
        when Types::TypeParameter then bind(declared.name, actual, bindings)
        when Types::Generic then unify_generic(declared, actual, bindings)
        when Types::Union then unify_union(declared, actual, bindings)
        when Types::ProcType
          actual.is_a?(Types::ProcType) ? unify(declared.return_type, actual.return_type, bindings) : bindings
        else bindings
        end
      end

      private

      def every(verdicts)
        return :no if verdicts.include?(:no)

        verdicts.include?(:maybe) ? :maybe : :yes
      end

      def some(verdicts)
        return :yes if verdicts.include?(:yes)

        verdicts.include?(:maybe) ? :maybe : :no
      end

      def assignable_to_one(declared, actual, bindings)
        case actual
        when Types::Unknown, Types::TypeParameter, Types::Never then return :maybe
        when Types::Union then return every(actual.members.map { |member| assignable?(declared, member, bindings) })
        end
        return actual == Types::NIL ? :yes : :no if declared == Types::NIL
        return proc_like?(actual) if declared.is_a?(Types::ProcType)

        name = class_name(declared)
        verdict = name ? assignable_to_class(name, actual, bindings) : :maybe
        verdict == :yes && declared.is_a?(Types::Nominal) && !declared.literal.nil? ? :maybe : verdict
      end

      def assignable_to_class(name, actual, bindings)
        if (interface = @signatures&.interface_method_names(name))
          return answers_all?(actual, interface)
        end
        alias_target = @signatures&.expand_alias(name)
        return assignable?(alias_target, actual, bindings) if alias_target
        return name == "NilClass" ? :yes : :no if actual == Types::NIL
        return :maybe unless name.match?(/\A[A-Z]/)

        # Boolean stands for `bool`, which Ruby code passes anything for, and
        # what reads from an IO rarely minds a StringIO.
        return :maybe if @tolerant && %w[Boolean IO File].include?(name)

        actual_name = class_name(actual) || (return :maybe)
        return :maybe if @tolerant && WIDENS_TO.fetch(actual_name, []).include?(name)
        # The value may be more than its type says: an object of a class
        # including the module, or of a class below the one it is known as.
        return :maybe if @classes.module?(actual_name) || @classes.descends?(name, actual_name)
        case @classes.descends?(actual_name, name)
        when true then :yes
        # `Animal` and `Zoo::Animal`: the shorter name may be the longer one,
        # written where it did not need its namespace.
        when false then last_segment(actual_name) == last_segment(name) ? :maybe : :no
        else :maybe
        end
      end

      WIDENS_TO = {
        "Integer" => %w[Float Complex Rational], "Float" => %w[Complex], "String" => %w[Symbol]
      }.freeze

      def last_segment(name) = name.split("::").last

      def class_name(type)
        case type
        when Types::Nominal then type.name
        when Types::ProcType then "Proc"
        when Types::NIL then "NilClass"
        when Types::Generic
          Types.class_object?(type) ? "Class" : type.name
        end
      end

      def proc_like?(actual)
        return :yes if actual.is_a?(Types::ProcType)

        name = class_name(actual)
        %w[Proc Method].include?(name) ? :yes : :maybe
      end

      # An interface is satisfied by having its methods, and only the names
      # of a class RBS declares are fully known here.
      # What Ruby asks of an argument by converting it. Lacking one is a
      # TypeError; lacking what some other interface names may only mean the
      # method comes from a library.
      CONVERSIONS = %w[to_str to_int to_ary to_hash to_proc to_path to_sym to_io to_a to_r to_c each].freeze

      def answers_all?(actual, methods)
        name = class_name(actual)
        name = "TrueClass" if name == "Boolean"
        return :maybe unless name

        known = @signatures.member_names("::#{name}")
        return :maybe if known.nil? || known.empty? || Signatures::Environment.unavailable?(known)

        return :yes if methods.all? { |method| known.include?(method) }

        CONVERSIONS.include?(methods.first) && methods.length == 1 ? :no : :maybe
      end

      def bind(name, actual, bindings)
        existing = bindings[name]
        merged = existing.nil? || existing.is_a?(Types::Unknown) ? actual : Types.join([existing, actual])
        bindings.merge(name => merged)
      end

      ENUMERABLE_INTERFACES = %w[_Each Enumerable _EachEntry].freeze

      def unify_generic(declared, actual, bindings)
        case actual
        when Types::Union
          return actual.members.reduce(bindings) { |bound, member| unify_generic(declared, member, bound) }
        when Types::Generic then nil
        else return bindings
        end

        if declared.elements.is_a?(Array) && actual.elements.is_a?(Array)
          return declared.elements.zip(actual.elements).reduce(bindings) do |bound, (d, a)|
            a ? unify(d, a, bound) : bound
          end
        end
        return unify(declared.type_arg, element_of(actual), bindings) if ENUMERABLE_INTERFACES.include?(declared.name)
        return bindings unless declared.name == actual.name

        declared.type_args.reverse.zip(actual.type_args.reverse).reduce(bindings) do |bound, (d, a)|
          a ? unify(d, a, bound) : bound
        end
      end

      def element_of(actual)
        return actual.type_arg unless actual.name == "Hash" && actual.type_args.length == 2

        Types.array_of(Types.normalize_union(actual.type_args), elements: actual.type_args)
      end

      # `Array[U] | U` given an Array binds U to its element; given
      # anything else, to the thing itself.
      def unify_union(declared, actual, bindings)
        actuals = actual.is_a?(Types::Union) ? actual.members : [actual]
        variables, shapes = declared.members.partition { |member| member.is_a?(Types::TypeParameter) }
        actuals.reduce(bindings) do |bound, member|
          shape = shapes.find { |candidate| same_shape?(candidate, member) }
          next unify(shape, member, bound) if shape
          next bound if member == Types::NIL && declared.members.include?(Types::NIL)

          variables.reduce(bound) { |inner, variable| unify(variable, member, inner) }
        end
      end

      def same_shape?(declared, actual)
        declared.is_a?(Types::Generic) && actual.is_a?(Types::Generic) && declared.name == actual.name
      end
    end
  end
end
