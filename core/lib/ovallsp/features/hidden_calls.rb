# frozen_string_literal: true

require "prism"
require_relative "../index/symbol_id"
require_relative "../types"

module Ovallsp
  module Features
    # The methods a method calls without writing their names as calls:
    # `super`, `send(:name)`, `map(&:name)`, and `initialize` through `new`.
    class HiddenCalls < Prism::Visitor
      SENDERS = %i[send public_send __send__].freeze

      # `[symbol id, Prism location]` for each call in `node`'s own body.
      def self.in(node, owner:, singleton:, analysis:, method_resolver:, hierarchy_index:)
        visitor = new(analysis, method_resolver)
        visitor.found.concat(visitor.above(node, owner, singleton, hierarchy_index)) if owner
        node.body&.accept(visitor)
        visitor.found
      end

      attr_reader :found

      def initialize(analysis, method_resolver)
        super()
        @analysis = analysis
        @method_resolver = method_resolver
        @found = []
      end

      # Another method's calls are its own.
      def visit_def_node(_node) = nil
      def visit_class_node(_node) = nil
      def visit_module_node(_node) = nil

      def visit_call_node(node)
        receiver, = @analysis.call_at(node)
        named = node.arguments&.arguments&.first
        if node.name == :new && receiver && Types.class_object?(receiver)
          add(receiver.type_arg, "initialize", node.message_loc)
        elsif SENDERS.include?(node.name) && receiver && named.respond_to?(:unescaped)
          add(receiver, named.unescaped, named.location)
        end
        super
      end

      def visit_block_argument_node(node)
        symbol = node.expression
        receiver, = @analysis.call_at(symbol) if symbol.is_a?(Prism::SymbolNode)
        add(receiver, symbol.unescaped, symbol.location) if receiver
        super
      end

      # What `super` reaches, for each place it is written.
      def above(node, owner, singleton, hierarchy_index)
        places = Supers.in(node)
        return [] if places.empty?

        chain = hierarchy_index.ancestors(owner, singleton: singleton).filter_map(&:name_or_nil)
        bare = Index::SymbolId.bare_name(owner)
        chain = chain.drop_while { |name| Index::SymbolId.bare_name(name) != bare }
                     .reject { |name| Index::SymbolId.bare_name(name) == bare }
        target = chain.lazy.filter_map { |name| resolve(Types.core(Index::SymbolId.bare_name(name)), node.name.to_s, singleton) }.first
        target ? places.map { |place| [target, place] } : []
      end

      private

      def add(receiver, name, location)
        target = resolve(receiver, name, false)
        @found << [target, location] if target
      end

      def resolve(receiver, name, singleton)
        candidates = @method_resolver.resolve(receiver_type: receiver, name: name, context: { singleton: singleton, implicit_self: true })
        candidates.reject { |candidate| candidate.declarations.empty? }.min_by(&:lookup_rank)&.symbol_id
      end

      class Supers < Prism::Visitor
        def self.in(node) = new.tap { |visitor| node.body&.accept(visitor) }.places

        attr_reader :places

        def initialize
          super
          @places = []
        end

        def visit_def_node(_node) = nil

        def visit_super_node(node)
          @places << node.keyword_loc
          super
        end

        def visit_forwarding_super_node(node)
          @places << node.location.copy(length: "super".length)
          super
        end
      end
    end
  end
end
