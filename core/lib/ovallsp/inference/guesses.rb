# frozen_string_literal: true

require "prism"
require_relative "../types"
require_relative "../index/symbol_id"

module Ovallsp
  module Inference
    # What a variable nothing says the type of most likely holds, from what
    # it is called and what is called on it.
    #
    # Ruby has nowhere to write a parameter's type, so `def ship(order)`
    # leaves `order.` with nothing to offer -- in the one place a list of
    # methods is wanted most. A reader takes `order` for an `Order` and is
    # nearly always right; so does this.
    #
    # It is a guess all the same. What offers something to choose from may
    # use it: completion, signature help, a jump. Nothing that asserts may:
    # no diagnostic, rename or reference is ever told of one, because the
    # inference they ask is not given this object at all.
    class Guesses
      # Everyday names for Ruby's own classes, tried in this order against
      # what is called on the variable.
      CORE = {
        "String" => %w[str string text line name path source content message title label url html body word key prefix suffix
                       pattern filename file_name dirname dir markup input output code indent indentation],
        "Hash" => %w[hash opts options attributes attrs params config headers env settings data metadata kwargs],
        "Array" => %w[array arr list args items lines names keys values elements words parts rows columns results stack],
        "Integer" => %w[index idx count size length num number offset position pos level width height limit amount total],
        "Time" => %w[time now date timestamp],
        "Symbol" => %w[sym symbol],
        "Set" => %w[set],
        "Proc" => %w[callback handler],
        "Range" => %w[range]
      }.freeze
      EVERYDAY = %w[String Array Hash Integer Symbol].freeze
      MAX_ALTERNATIVES = 3
      # A method this many classes have says nothing about which it is.
      MAX_OWNERS = 40
      MAX_SCOPES = 2_000

      def initialize(services)
        @services = services
        @scopes = {}.compare_by_identity
      end

      # The methods called on each variable under `node`, by how it is
      # written.
      def uses_in(node)
        @scopes.clear if @scopes.size > MAX_SCOPES
        @scopes[node] ||= Uses.new.tap { |uses| node.accept(uses) }.found
      end

      # nil where neither the name nor the uses say anything.
      def type_of(written, uses, nesting)
        name = written.to_s.delete_prefix("@").delete_prefix("@").delete_prefix("_")
        called = uses.fetch(written.to_s, [])
        key = [name, called, nesting]
        answers = kept
        return answers[key] if answers.key?(key)

        called = called.reject { |method| every_object?(method) }.to_a
        answers[key] = by_name(name, called, nesting) || by_core_name(name, called) ||
                       by_short_name(name, called) || by_core_use(called) || by_use(called, nesting)
      end

      # Which methods are called on what.
      class Uses < Prism::Visitor
        attr_reader :found

        def initialize
          super
          @found = Hash.new { |all, name| all[name] = Set.new }
        end

        def visit_call_node(node)
          written = self.class.written(node.receiver) unless self.class.being_written?(node)
          @found[written] << node.name.to_s if written
          super
        end

        # `order.` with nothing after it takes the next line for its method,
        # or the name that finishes the line for it.
        def self.being_written?(node)
          return true if node.name.to_s == UnfinishedLine::NAMELESS

          node.message_loc && node.call_operator_loc && node.message_loc.start_line > node.call_operator_loc.start_line
        end

        # A variable or a method called on nothing, as it is written.
        def self.written(node)
          case node
          when Prism::LocalVariableReadNode, Prism::InstanceVariableReadNode, Prism::ClassVariableReadNode then node.name.to_s
          when Prism::CallNode then node.name.to_s if node.receiver.nil? && node.arguments.nil? && node.block.nil?
          end
        end
      end

      private

      def kept
        now = @services.generation
        held = @kept
        held = @kept = [now, {}] unless held&.first == now
        held.last
      end

      # `return_item` is a ReturnItem, or an Item; `orders`, a list of them.
      def by_name(name, called, nesting)
        words = name.delete_suffix("?").split("_").reject(&:empty?)
        words.each_index do |from|
          written = words.drop(from).map(&:capitalize).join
          found = named(written, called, nesting) and return found
          next unless written.end_with?("s")

          element = named(written.end_with?("ies") ? "#{written.delete_suffix('ies')}y" : written.delete_suffix("s"), [], nesting)
          return Types.array_of(element) if element && answers_most?("Array", called)
        end
        nil
      end

      def named(simple, called, nesting)
        return nil if simple.length < 3

        home = nesting.first.to_s.split("::")
        candidates = @services.workspace_index.class_names(simple)
        candidates = candidates.sort_by do |candidate|
          [-candidate.split("::").zip(home).take_while { |one, other| one == other }.length, candidate.length, candidate]
        end
        found = candidates.first(MAX_OWNERS).find { |candidate| answers_most?(candidate, called) }
        found && Types.core(found)
      end

      # `doc` for a Document, and `node` for a ParseNode, in a project that has one.
      def by_short_name(name, called)
        return nil if name.length < 3 || called.empty?

        short = name.split("_").map(&:capitalize).join
        either(own_class_names.select do |known|
          known.rpartition("::").last.then { |simple| simple.start_with?(short) || simple.end_with?(short) } && answers_all?(known, called)
        end)
      end

      def own_class_names
        kept[:own] ||= @services.workspace_index.own_class_names.map { |name| Index::SymbolId.bare_name(name) }.sort
      end

      def by_core_name(name, called)
        CORE.each do |core, names|
          next unless names.any? { |known| name == known || name.end_with?("_#{known}") } && answers_all?(core, called)

          return core == "Array" ? Types.array_of(Types::UNKNOWN) : Types.core(core)
        end
        nil
      end

      def by_core_use(called)
        return nil if called.empty?

        either(EVERYDAY.select { |core| answers_all?(core, called) })
      end

      # The classes that have everything that is called on it.
      def by_use(called, nesting)
        owners = called.flat_map do |method|
          found = @services.workspace_index.method_owners(method, kind: :instance_method)
          found.length > MAX_OWNERS ? [] : found
        end
        owners = owners.map { |owner| Index::SymbolId.bare_name(owner) }.uniq.first(MAX_OWNERS * 2)
        fitting = owners.select { |owner| answers_all?(owner, called) }
        fitting = fitting.reject { |owner| fitting.any? { |other| other != owner && descends?(owner, other) } }
        return either(fitting) if fitting.length <= MAX_ALTERNATIVES

        either(fitting.select { |owner| owner.split("::").first == nesting.last.to_s.split("::").first })
      end

      def either(names)
        return nil if names.empty? || names.length > MAX_ALTERNATIVES

        Types.normalize_union(names.map { |name| name == "Array" ? Types.array_of(Types::UNKNOWN) : Types.core(name) })
      end

      def descends?(name, other)
        @services.hierarchy_index.ancestors(name).any? { |entry| entry.identified? && Index::SymbolId.bare_name(entry.name) == other }
      end

      # Classes that define methods as they run show only some of them.
      def answers_most?(owner, called)
        return true if called.empty?

        answered = called.count { |method| answers?(owner, method) }
        answered >= 2 || answered * 2 >= called.length
      end

      def answers_all?(owner, called) = called.all? { |method| answers?(owner, method) }

      def answers?(owner, method)
        nominal = Types.core(owner)
        return true if @services.method_resolver.resolve(receiver_type: nominal, name: method).any?

        @services.method_resolver.lookup_owners(nominal).any? { |name, singleton| !singleton && declared?(name, method) } ||
          declared?(owner, method)
      end

      def every_object?(method)
        kept.fetch([:every, method]) { |key| kept[key] = %w[Object Kernel BasicObject].any? { |owner| declared?(owner, method) } }
      end

      def declared?(owner, method)
        !@services.signatures&.method_signatures(
          Index::SymbolId.new(kind: :instance_method, owner: Index::SymbolId.qualify_owner(owner), name: method, discriminator: nil)
        ).nil?
      end
    end
  end
end
