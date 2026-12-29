# frozen_string_literal: true

require_relative "../types"

module Ovallsp
  module Inference
    # The container methods whose signature says less than Ruby does:
    # `compact` is declared to answer the same elements it was given, `sum`
    # and `flatten` to answer `untyped`, and none of them can say what a
    # literal's third element was.
    class ContainerMethods
      # What a container of these holds. Nothing but nil is places for
      # something put there later.
      def self.held(types)
        type = Types.normalize_union(types)
        type == Types::NIL ? Types.normalize_union([type, Types::UNKNOWN]) : type
      end

      ELEMENT_OR_NIL = %i[first last sample pop shift].freeze
      LOOKUPS = %i[[] fetch dig at].freeze
      # Enumerators RBS declares as producing `Array[untyped]`, because the
      # block that decides comes later: `list.map.with_index { ... }`.
      INDEXED = %i[with_index each_with_index].freeze
      NUMERIC = %w[Integer Float Rational Complex BigDecimal].freeze
      REDUCERS = %i[inject reduce].freeze

      def initialize(resolver)
        @resolver = resolver
      end

      # nil when there is nothing better to say than the signature does.
      def resolve(receiver, call)
        return nil unless receiver.is_a?(Types::Generic)

        looked_up = lookup(receiver, call)
        return looked_up if looked_up

        case receiver.name
        when "Array" then on_array(receiver, call)
        when "Hash" then on_hash(receiver, call)
        when "Enumerator" then on_enumerator(receiver, call)
        end || on_enumerable(receiver, call)
      end

      # The type `receiver` has after a method that adds to it, or nil when
      # `call` is not one: what lets `list = []; list << user` know a list
      # of users.
      def grown(receiver, call)
        return nil unless receiver.is_a?(Types::Generic)

        case [receiver.name, call.name]
        in ["Array", :<< | :push | :append | :unshift | :prepend] then grow_array(receiver, call.positionals)
        in ["Array", :concat]
          grow_array(receiver, call.positionals.map { |type| type.is_a?(Types::Generic) ? type.type_arg : Types::UNKNOWN })
        in ["Array", :[]=] then grow_array(receiver, call.positionals.last(1))
        in ["Hash", :[]= | :store] if call.positional_count == 2 then grow_hash(receiver, call)
        in ["Hash" | "Array", :merge! | :update | :delete | :clear | :replace | :fill | :compact! | :delete_if]
          receiver.elements && receiver.with(elements: nil)
        in ["Array", :map! | :collect!] then Types.array_of(Types::UNKNOWN)
        in ["Set", :<< | :add] then grow_array(receiver, call.positionals)
        else nil
        end
      end

      private

      def lookup(receiver, call)
        return nil unless LOOKUPS.include?(call.name) && !call.block
        return nil if call.positional_count.nil? || call.positionals.empty?
        return nil if %i[[] at].include?(call.name) && call.positionals.length > 1

        key = call.literal_arguments.first
        found = element_at(receiver, key) unless key.nil?
        return nil if found.nil?
        return found unless call.name == :dig && call.positionals.length > 1

        @resolver.resolve(found, Call.new(name: :dig, positionals: call.positionals.drop(1),
                                          literal_arguments: call.literal_arguments.drop(1)))
      end

      # A field a literal gave nil is one something else fills in later.
      def element_at(receiver, key)
        elements = receiver.elements
        type = case elements
               when Array then key.is_a?(Integer) ? elements[key] : nil
               # What a literal does not show was put there since.
               when Hash then elements.fetch(key) { elements.empty? ? nil : Types::UNKNOWN }
               end
        type == Types::NIL ? Types::UNKNOWN : type
      end

      def on_array(receiver, call)
        element = receiver.type_arg
        case call.name
        when *ELEMENT_OR_NIL
          return nil unless call.bare? && !call.block

          known = receiver.elements && { first: receiver.elements.first, last: receiver.elements.last }[call.name]
          known && known != Types::NIL ? known : Types.normalize_union([element, Types::NIL])
        when :map!, :collect! then call.block && Types.array_of(call.block.call([element]))
        when :compact then Types.array_of(Types.remove_nil(element))
        when :flatten then call.bare? ? Types.array_of(flattened(element)) : nil
        when :to_a, :entries then receiver
        end
      end

      def on_hash(receiver, call)
        return nil unless call.name == :compact

        key, value = key_and_value(receiver)
        Types.hash_of(key, Types.remove_nil(value))
      end

      def key_and_value(receiver)
        receiver.type_args.length == 2 ? receiver.type_args : [Types::UNKNOWN, receiver.type_arg]
      end

      def on_enumerator(receiver, call)
        return nil unless call.block && INDEXED.include?(call.name) && receiver.type_args.length == 2

        produced = receiver.type_args.last
        return nil unless produced.is_a?(Types::Generic) && produced.name == "Array" &&
                          produced.type_arg.is_a?(Types::Unknown)

        element = receiver.type_args.first
        answer = call.block.call([element, Types.core("Integer")])
        # A list of who knows what looks the same whether `map` or `each`
        # is behind this, and `each` answers the list it was given.
        Types.array_of(element.is_a?(Types::Unknown) ? Types.join([answer, Types::UNKNOWN]) : answer)
      end

      def on_enumerable(receiver, call)
        element = each_element(receiver)
        return nil unless element

        case call.name
        when :to_h then call.bare? && !call.block ? pairs_to_hash(element) : nil
        when :sum then sum(element, call)
        when *REDUCERS then reduce_by_name(element, call)
        when :each_with_object, :with_object then with_memo(element, call)
        end
      end

      def each_element(receiver)
        case receiver.name
        when "Hash"
          pair = key_and_value(receiver)
          Types.array_of(Types.normalize_union(pair), elements: pair)
        when "Array", "Set", "Range", "Enumerator", "Enumerator::Lazy", "Relation", "CollectionProxy"
          receiver.type_args.first
        end
      end

      def pairs_to_hash(element)
        return nil unless element.is_a?(Types::Generic) && element.elements.is_a?(Array) && element.elements.length == 2

        Types.hash_of(*element.elements)
      end

      def sum(element, call)
        value = call.block ? call.block.call([element]) : element
        initial = call.positionals.first
        # Without one, an empty list sums to the Integer 0, which is a
        # number like any other for every purpose the answer is put to.
        return initial if initial && (Types.uncertain?(value) || initial == value)

        [initial, value].compact.all? { |type| numeric?(type) } ? value : initial
      end

      def numeric?(type) = type.is_a?(Types::Nominal) && NUMERIC.include?(type.name)

      # `inject(:+)`: the operator's own answer for two elements.
      def reduce_by_name(element, call)
        operator = call.literal_arguments[call.positionals.length - 1] if call.positionals.length.between?(1, 2)
        return nil unless operator.is_a?(Symbol) && !call.block

        start = call.positionals.length == 2 ? call.positionals.first : element
        @resolver.resolve(start, Call.simple(operator, [element]))
      end

      def with_memo(element, call)
        memo = call.positionals.first
        return nil unless memo && call.block

        call.block.call([element, memo])
        call.block.final_parameters[1] || memo
      end

      def flattened(element)
        case element
        when Types::Union then Types.normalize_union(element.members.map { |member| flattened(member) })
        when Types::Generic then element.name == "Array" ? flattened(element.type_arg) : element
        else element
        end
      end

      def grow_array(receiver, added)
        return nil if added.empty?

        fresh = receiver.elements == []
        types = fresh ? added : [receiver.type_arg, *added]
        receiver.with(type_args: [held(types)], elements: nil)
      end

      def grow_hash(receiver, call)
        key_type, value_type = call.positionals
        if receiver.elements == {}
          literal = call.literal_arguments.first
          return receiver.with(type_args: [key_type, held([value_type])], elements: literal ? { literal => value_type } : nil)
        end

        key, value = key_and_value(receiver)
        literal = call.literal_arguments.first
        elements = receiver.elements.merge(literal => value_type) if receiver.elements && literal
        receiver.with(type_args: [Types.normalize_union([key, key_type]), held([value, value_type])],
                      elements: elements)
      end

      def held(types) = ContainerMethods.held(types)
    end
  end
end
