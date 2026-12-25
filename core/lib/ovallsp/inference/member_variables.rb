# frozen_string_literal: true

require_relative "../types"
require_relative "../index/symbol_id"

module Ovallsp
  module Inference
    # What a class's instance and class variables hold: everything any of
    # its methods assigns to one, wherever the class is reopened and
    # whatever it inherits.
    class MemberVariables
      # `local` is a document being analysed, whose own definitions are
      # read from its syntax tree rather than from the index.
      def initialize(services:, trail:, local: nil)
        @services = services
        @trail = trail
        @local = local
        @scopes = {}
      end

      # Whether what is read while part of the answer is missing is read
      # again once it is there.
      def rereads? = !@local.nil?

      # Follows whichever evaluation is asking.
      attr_writer :trail

      def scope(owner, singleton:)
        @scopes[[owner, singleton]] ||= Scope.new(self, owner, singleton)
      end

      class Scope
        ATTEMPTS = 3

        def initialize(members, owner, singleton)
          @members = members
          @owner = owner
          @singleton = singleton
          @types = {}
          @collecting = {}
          @short = Hash.new(0)
        end

        # nil when nothing assigns `name`, or nothing but the assignment
        # being evaluated right now does.
        def type_of(name)
          return @types[name] if @types.key?(name)
          return @members.reentered(@collecting[name]) if @collecting.key?(name)

          collected = @collecting[name] = []
          whole = @members.uninterrupted do
            @members.each_assignment(@owner, name, @singleton) { |types| collected.concat(types) }
          ensure
            @collecting.delete(name)
          end
          collected << Types::UNKNOWN unless whole || collected.empty? || @members.rereads?
          type = collected.empty? ? nil : settled(collected)
          # Part of an answer is not remembered as the answer.
          # -- until it has come out short often enough that it always will.
          @short[name] += 1 unless whole
          @types[name] = type if whole || @short[name] >= ATTEMPTS
          type
        end

        def names = @members.names(@owner, @singleton)

        private

        # Only ever nil means assigned by something out of sight.
        def settled(types)
          joined = Types.join(types)
          joined == Types::NIL || joined.is_a?(Types::Never) ? Types::UNKNOWN : joined
        end
      end

      # Whether the block ran without meeting something already under way.
      def uninterrupted
        trail = @trail
        before = trail.status
        trail.status = :complete
        yield
        trail.status == :complete
      ensure
        trail.status = before unless before == :complete
      end

      def reentered(types)
        @trail.status = :recursive_widened if @trail.status == :complete
        joined = Types.join(types) unless types.empty?
        # `@length = nil` in `initialize`, with the rest still to be read.
        joined == Types::NIL ? Types::UNKNOWN : joined
      end

      def each_assignment(owner, name, singleton)
        @local&.member_assignments(owner, name.to_s, singleton) { |types| yield types }
        declarations(owner, singleton) do |symbol_id, body|
          next unless body.include?(name.to_s)

          summary = @services.method_analyzer.summarize(symbol_id: symbol_id, trail: @trail)
          @trail.depend_on(summary)
          types = summary.variable_writes[name]
          yield [types] if types
        end
      end

      def names(owner, singleton)
        found = @local ? @local.member_names(owner, singleton) : []
        declarations(owner, singleton) do |_symbol_id, body|
          found.concat(body.scan(WRITTEN_NAME).flatten) if body.include?("@")
        end
        found.uniq
      end

      WRITTEN_NAME = /(@{1,2}[a-z_]\w*)(?=\s*(?:=(?![=~>])|\|\|=|&&=|[-+*\/%|&^]=|<<|,))/i

      private

      # Every method of the class and of what it inherits, `initialize`
      # first: it is where a variable's type is usually plainest. A gem's
      # variables are its own business, except to its own methods.
      def declarations(owner, singleton)
        index = @services.workspace_index
        return unless index && @services.method_analyzer

        chain(owner, singleton).each do |name, on_singleton|
          ids = index.method_symbol_ids(name, kind: on_singleton ? :singleton_method : :instance_method)
          ids.sort_by { |id| [id.name == "initialize" ? 0 : 1, id.name] }.each do |symbol_id|
            index.declarations_with_uri(symbol_id).each do |uri, declaration|
              next if @local && uri == @local.uri
              next if name != owner && Index::SymbolId.bare_name(name) != owner && index.library?(uri)

              body = index.body_source(uri, declaration)
              yield symbol_id, body if body
            end
          end
        end
      end

      def chain(owner, singleton)
        nominal = Types::Nominal.new(name: owner, rooted: true)
        owners = @services.method_resolver&.lookup_owners(nominal, singleton: singleton) || []
        owners = [[owner, singleton]] if owners.empty?
        owners.reject { |name, _| %w[Object Kernel BasicObject Class Module].include?(Index::SymbolId.bare_name(name)) }
      end
    end
  end
end
