# frozen_string_literal: true

require_relative "../index/symbol_id"

module Ovallsp
  module Rename
    # Everything that has to be renamed together with one name, because one
    # word in the source spells more than one of them, or because Ruby finds
    # the one by the other's name:
    #
    # - `attr_accessor :name` is `name`, `name=` and `@name`
    # - `order.total += 1` is `total` and `total=`
    # - a `def` under `module_function` is a method of the module and of what
    #   includes it
    # - a keyword parameter is a variable of the method and what its callers
    #   write, and an override takes the same ones
    # - an override is found by the name of what it overrides
    # - a class and what it inherits from share their instance variables
    class Family
      # What each macro makes of the word it is given.
      ATTRIBUTES = { attr_accessor: ["", "="], attr_reader: [""], attr_writer: ["="], attr: [""] }.freeze

      def initialize(index:, references:, relations:)
        @index = index
        @references = references
        @relations = relations
      end

      def of(symbol_id)
        members = []
        waiting = [symbol_id]
        until waiting.empty?
          member = waiting.shift
          next if members.include?(member)

          members << member
          waiting.concat(companions(member))
        end
        members
      end

      # A keyword parameter's two sides, or nothing.
      def parameter(symbol_id)
        case symbol_id.kind
        when :local_variable then keyword_of(symbol_id).flat_map { |found| [found, symbol_id] }
        when :keyword then [symbol_id, *variables_of(symbol_id)]
        else []
        end
      end

      # The macros `symbol_id` is declared by, by name.
      def macros(symbol_id)
        @index.declarations_with_uri(symbol_id).select { |_, found| found.origin == :generated }.map do |uri, found|
          fact = @index.summary_for_uri(uri)&.generated_method_facts&.find do |candidate|
            candidate.name == symbol_id.name && candidate.kind == symbol_id.kind && candidate.source_location == found.location
          end
          fact&.origin
        end
      end

      def method_of(keyword)
        kind, name = keyword.discriminator
        Index::SymbolId.new(kind: kind, owner: keyword.owner, name: name, discriminator: nil)
      end

      # Whether an installed gem's method takes it.
      def library_keyword?(keyword)
        @index.declarations_with_uri(method_of(keyword)).any? do |uri, found|
          @index.library?(uri) && found.parameters.any? { |parameter| parameter.name.to_s == keyword.name }
        end
      end

      private

      def companions(member)
        case member.kind
        when :instance_method, :singleton_method 
          overrides(member) + spelled_with(member) + updated_with(member) + module_function_twin(member)
        when :ivar then attributes_of(member) + inherited_variables(member)
        when :cvar then inherited_variables(member)
        when :constant then redefinitions(member)
        when :local_variable then keyword_of(member)
        when :keyword then variables_of(member) + overriding_keywords(member)
        else []
        end
      end

      def keyword_of(member)
        written = @references.references(member).select(&:write)
        written.flat_map do |found|
          at_the_same_place(found, :keyword).map do |keyword|
            method = Index::SymbolId.new(kind: keyword.singleton ? :singleton_method : :instance_method, owner: keyword.owner,
                                         name: keyword.arguments[:method], discriminator: nil)
            Index::SymbolId.keyword(method, keyword.name)
          end
        end
      end

      def variables_of(member)
        @references.references(member).select(&:write).flat_map do |found|
          at_the_same_place(found, :local_variable).map { |variable| Index::SymbolId.local(found.uri, variable) }
        end
      end

      def at_the_same_place(reference, kind)
        candidates = @index.summary_for_uri(reference.uri)&.reference_candidates || []
        candidates.select { |found| found.kind == kind && found.write && found.location == reference.location }
      end

      def overriding_keywords(member)
        method = method_of(member)
        others = overrides(method) + module_function_twin(method)
        others.map { |other| Index::SymbolId.keyword(other, member.name) }
              .select { |other| @references.references(other).any?(&:write) || library_keyword?(other) }
      end

      def overrides(member)
        @index.method_owners(member.name, kind: member.kind)
              .select { |owner| owner != member.owner && @relations.related?(member.owner, owner) }
              .map { |owner| member.with(owner: owner) }
      end

      # `self.class::LIMIT` reads whichever a subclass has.
      def redefinitions(member)
        @index.constant_declaration_owners(member.name)
              .select { |owner| owner && member.owner && owner != member.owner && @relations.related?(member.owner, owner) }
              .map { |owner| member.with(owner: owner) }
      end

      def spelled_with(member)
        suffixes = macros(member).flat_map { |macro| ATTRIBUTES.fetch(macro, []) }.uniq
        return [] if suffixes.empty?

        word = member.name.delete_suffix("=")
        suffixes.map { |suffix| member.with(name: "#{word}#{suffix}") } + [variable_of(member, word)]
      end

      def variable_of(member, word)
        Index::SymbolId.new(kind: :ivar, owner: member.owner, name: "@#{word}",
                            discriminator: member.kind == :singleton_method ? :class_level : nil)
      end

      # `module_function` makes two methods of one `def`.
      def module_function_twin(member)
        twin = member.with(kind: member.kind == :instance_method ? :singleton_method : :instance_method)
        places = [member, twin].map do |found|
          @index.declarations_with_uri(found).filter_map { |uri, declared| [uri, declared.name_location] if declared.name_location }
        end
        places.reduce(:&).any? ? [twin] : []
      end

      def updated_with(member)
        other = member.name.end_with?("=") ? member.name.delete_suffix("=") : "#{member.name}="
        other = member.with(name: other)
        places = places_of(member)
        places.any? && places.intersect?(places_of(other)) ? [other] : []
      end

      def places_of(member) = @references.references(member).to_set { |found| [found.uri, found.location] }

      def attributes_of(member)
        kind = member.discriminator == :class_level ? :singleton_method : :instance_method
        ["", "="].map { |suffix| member.with(kind: kind, name: "#{member.name.delete_prefix("@")}#{suffix}", discriminator: nil) }
                 .select { |method| macros(method).any? { |macro| ATTRIBUTES.key?(macro) } }
      end

      def inherited_variables(member)
        @references.symbols(kind: member.kind, name: member.name).select do |other|
          other.discriminator == member.discriminator && other.owner && member.owner &&
            other.owner != member.owner && @relations.related?(member.owner, other.owner)
        end
      end
    end
  end
end
