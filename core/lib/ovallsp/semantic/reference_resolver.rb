# frozen_string_literal: true

require_relative "../index/reference"
require_relative "../index/symbol_id"
require_relative "../types"
require_relative "../diagnostics/constant_lookup"
require_relative "receiver_resolution"

module Ovallsp
  module Semantic
    # Turns one file's Index::ReferenceCandidate list into confirmed
    # Index::Reference values -- the "semantic resolution" half of Task
    # 014's two-phase design
    # (docs/design/tasks/014-reference-index-and-find-references.md).
    #
    # - :local_variable/:ivar/:cvar candidates resolve purely from lexical
    #   structure already captured on the candidate itself (scope id /
    #   owner) -- never ambiguous, no workspace lookup needed.
    # - :constant candidates resolve against WorkspaceIndex, scoped to
    #   class/module declarations only (the same "動的/複雑な定数解決は
    #   対象外" boundary Task 009's ancestor resolution already draws) --
    #   a plain `VALUE = 5`-style constant's *references* aren't resolved
    #   by this MVP (its declaration is still indexed, just not linked to
    #   from a usage site).
    # - :method_call candidates need a receiver type: an implicit-self or
    #   literal-constant receiver resolves without re-parsing anything;
    #   an arbitrary expression receiver (`user.name`) requires querying
    #   LocalInferencer at the position ParserService recorded for it,
    #   the same "receiver type at the position just before the call"
    #   technique Task 013's Server#receiver_type_before_dot uses.
    class ReferenceResolver
      def initialize(workspace_index:, method_resolver:, local_inferencer:, model_registry: nil, route_registry: nil,
                     signatures: nil, given: ->(_uri) { {} }, view_owner: ->(_uri) {})
        @workspace_index = workspace_index
        @method_resolver = method_resolver
        @local_inferencer = local_inferencer
        @model_registry = model_registry
        @route_registry = route_registry
        @signatures = signatures
        # A template's instance variables: their types, and the class they
        # are assigned in.
        @given = given
        @view_owner = view_owner
      end

      # **The result is not aligned with the input.** It is a `filter_map`:
      # a candidate that resolves to nothing is dropped, so the answer is
      # shorter than what was passed and index `n` of one is not index `n`
      # of the other. Every caller respects that today by shape rather than
      # by having been told -- four pass a single-element array, two
      # iterate -- and the first one to zip the two lists would be wrong on
      # the first declining candidate, silently and only in a workspace
      # where something declines. Said here because it was said nowhere,
      # and `reference_resolver_spec.rb` has the example. `024.308`.
      #
      # `document` is only consulted for :method_call candidates whose
      # receiver needs live type inference; every other candidate kind
      # ignores it entirely (may be nil for callers that already know
      # their file has none of those, though every real caller has one).
      def resolve(document, candidates, uri:, generation:)
        place = Place.new(document, uri, generation, constant_lookup, nil, nil)
        candidates.filter_map { |candidate| resolve_candidate(candidate, place) }
      end

      def receiver_type_for(document, candidate)
        receiver_type_at(Place.new(document, document&.uri, nil, nil, nil, nil), candidate)
      end

      private

      # One file being resolved, with what is worked out for it once.
      Place = Struct.new(:document, :uri, :generation, :constants, :given, :view_owner)
      private_constant :Place

      def receiver_type_at(place, candidate)
        place.given ||= place.document ? @given.call(place.uri) : {}
        ReceiverResolution.receiver_type_for(@workspace_index, place.document, candidate, @local_inferencer, place.given)
      end

      def constant_lookup
        Diagnostics::ConstantLookup.new(index: @workspace_index, hierarchy: @method_resolver.hierarchy_index, signatures: @signatures)
      end

      def resolve_candidate(candidate, place)
        case candidate.kind
        when :local_variable then resolve_local(candidate, place)
        when :ivar, :cvar then resolve_ivar_or_cvar(candidate, place)
        when :constant, :constant_name then resolve_constant(candidate, place)
        when :method_call then resolve_method_call(candidate, place)
        when :method_name then resolve_method_name(candidate, place)
        when :super then resolve_super(candidate, place)
        when :keyword then resolve_keyword(candidate, place)
        end
      end

      # **A local variable never spans files, and the identity has to say
      # so.** Scope ids are counted per file, so `"#{owner}##{scope_id}"`
      # alone puts two files' locals under one id whenever their counters
      # and their cref owner agree -- which for a top-level `def` (owner
      # nil) is the first method of any two such files, and for a class
      # reopened across files is ordinary Rails.
      #
      # Renaming one then produced a WorkspaceEdit against a file the
      # user never opened. That is a worse failure than a rename that
      # leaves one file wrong, and it is why the `uri` -- already a
      # parameter here for the location -- is part of the identity now.
      # `024.278`.
      #
      # A method rename must still cross files and does: it is only this
      # kind whose scope is one file by construction, and only this
      # branch that is qualified.
      def resolve_local(candidate, place)
        build_reference(candidate, Index::SymbolId.local(place.uri, candidate), :high, :source, nil, place)
      end

      def resolve_ivar_or_cvar(candidate, place)
        # `@a` in a class's own body and `@a` in its methods are two variables.
        side = :class_level if candidate.kind == :ivar && candidate.singleton
        # Outside any class, `@a` is another variable in every file; in a
        # template it is the controller's.
        owner = candidate.owner || (place.view_owner ||= [@view_owner.call(place.uri)]).first
        side = place.uri unless owner
        symbol_id = Index::SymbolId.new(kind: candidate.kind, owner: owner, name: candidate.name,
                                         discriminator: side)
        build_reference(candidate, symbol_id, :high, :source, nil, place)
      end

      # **The declaration's own SymbolId, not one rebuilt from a name and
      # a kind.** Rebuilding had to supply an `owner` that neither
      # `#resolve_type_name` nor `#type_kind` carries, and the `nil` it
      # supplied is right only for the compact spelling: `module Api;
      # class Widget` is declared under `::Api`, so the rebuilt id
      # matched no declaration at all. `Rename::Planner` found none, and
      # prepareRename -- which sees declarations and nothing else until
      # something has rebuilt the reference index -- refused the class
      # while offering `class Api2::Widget2` at the identical caret
      # (`024.244`).
      #
      # `lexical_nesting` is passed because a bare name written inside a
      # namespace means *that* namespace's class. `ReferenceCandidate`
      # has carried it since 0.2.10 and the receiver path already walks
      # it; this path did not, so a caret on one of two same-named
      # classes in different namespaces answered about the other one, and
      # renaming it rewrote both `class` lines. Handing back the declared
      # identity without this would have made that answer confident
      # rather than merely reachable.
      #
      # A constant that is a value is looked for the way Ruby does and no
      # other: a name alone says nothing about which `LIMIT` it is.
      def resolve_constant(candidate, place)
        return nil if candidate.receiver

        name = place.constants.resolve(candidate.name.to_s, nesting: candidate.lexical_nesting)
        # `class Api::Widget` declares what nothing declares an `Api` for.
        symbol_id = declared_constant(name || candidate.name.delete_prefix("::"))
        return nil unless symbol_id

        build_reference(candidate, symbol_id, :high, :source, nil, place)
      end

      def declared_constant(name)
        return @workspace_index.resolve_type_symbol("::#{name}") if @workspace_index.type_kind("::#{name}")

        scope, _, simple = name.rpartition("::")
        owner = scope.empty? ? nil : Index::SymbolId.qualify_owner(scope)
        return nil unless @workspace_index.constant_declaration_owners(simple).include?(owner)

        Index::SymbolId.new(kind: :constant, owner: owner, name: simple, discriminator: nil)
      end

      # A macro's argument may be any word at all, so it names a method
      # only where a file declares one.
      def resolve_method_name(candidate, place)
        receiver_type = receiver_type_at(place, candidate) or return nil

        candidate_of(candidate, receiver_type, place) { |found| found.declarations.any? } ||
          resolve_via_model_registry(candidate, receiver_type, place)
      end

      def resolve_keyword(candidate, place)
        method, confidence = method_taking(candidate, place)
        method && build_reference(candidate, Index::SymbolId.keyword(method, candidate.name), confidence, :source, nil, place)
      end

      def method_taking(candidate, place)
        kind, name = candidate.arguments.values_at(:of, :method)
        if kind == :def
          return [Index::SymbolId.new(kind: candidate.singleton ? :singleton_method : :instance_method, owner: candidate.owner,
                                      name: name, discriminator: nil), :high]
        end

        called = resolve_candidate(candidate.with(kind: kind, name: name, arguments: nil, implicit_hash_value: false), place)
        [called.symbol_id, called.confidence] if called && %i[instance_method singleton_method].include?(called.symbol_id.kind)
      end

      def resolve_super(candidate, place)
        owner = Index::SymbolId.bare_name(candidate.owner)
        above = @method_resolver.hierarchy_index.ancestors(candidate.owner, singleton: candidate.singleton)
                                .filter_map(&:name_or_nil).map { |name| Index::SymbolId.bare_name(name) }
                                .drop_while { |name| name != owner }.reject { |name| name == owner }
        kind = candidate.singleton ? :singleton_method : :instance_method
        symbol_id = above.lazy.map { |name| Index::SymbolId.new(kind: kind, owner: name, name: candidate.name, discriminator: nil) }
                         .find { |found| @workspace_index.declarations_with_uri(found).any? }
        symbol_id && build_reference(candidate, symbol_id, :high, :source, nil, place).with(by_name: false)
      end

      def resolve_method_call(candidate, place)
        receiver_type = receiver_type_at(place, candidate)
        made = constructor(candidate, receiver_type)
        return build_reference(candidate, made, :high, :source, receiver_type, place).with(by_name: made.name == "new") if made

        resolved = receiver_type && (resolve_via_method_resolver(candidate, receiver_type, place) ||
                                      resolve_via_model_registry(candidate, receiver_type, place))
        return resolved if resolved

        # Tried whenever receiver-based resolution found nothing -- not
        # just when there was no receiver type at all -- since the
        # overwhelmingly common shape for a route helper call
        # (`user_path(@user)`) is a bare call written *inside* some
        # class body, where #receiver_type_for already resolves a
        # (fruitless) Nominal for that enclosing class.
        resolve_route_helper(candidate, place)
      end

      # The `initialize` that `Widget.new` runs, or a `new` of its own.
      def constructor(candidate, receiver_type)
        return nil if candidate.name != "new" || receiver_type.nil? || (candidate.receiver.nil? && !candidate.singleton)

        made = Types.class_object?(receiver_type) ? receiver_type.type_arg : receiver_type
        # A constant in front of `new` is read as the class it names.
        return nil if candidate.receiver.is_a?(Hash) && made.equal?(receiver_type)

        [[Types.class_object(made), "new"], [made, "initialize"]].each do |type, name|
          found = @method_resolver.resolve(receiver_type: type, name: name, context: { implicit_self: true })
                                  .reject { |match| match.declarations.empty? }.min_by(&:lookup_rank)
          return found.symbol_id if found
        end
        nil
      end

      def resolve_via_method_resolver(candidate, receiver_type, place) =
        candidate_of(candidate, receiver_type, place) { true }

      def candidate_of(candidate, receiver_type, place, &wanted)
        context = { singleton: candidate.singleton, implicit_self: candidate.receiver.nil? }
        matches = @method_resolver.resolve(receiver_type: receiver_type, name: candidate.name, context: context).select(&wanted)
        return nil if matches.empty?

        best = matches.min_by(&:lookup_rank)
        confidence = matches.any?(&:conditional) ? :low : :high
        build_reference(candidate, best.symbol_id, confidence, :source, receiver_type, place)
          .with(by_name: best.symbol_id.name.to_s == candidate.name.to_s)
      end

      def resolve_via_model_registry(candidate, receiver_type, place)
        return nil unless @model_registry && receiver_type.is_a?(Types::Nominal)

        model_name = receiver_type.name
        return nil unless @model_registry.known_model?(model_name)

        member_kind =
          if @model_registry.column(model_name, candidate.name) then :active_record_column
          elsif @model_registry.association(model_name, candidate.name) then :active_record_association
          end
        return nil unless member_kind

        symbol_id = Index::SymbolId.new(kind: member_kind, owner: model_name, name: candidate.name, discriminator: nil)
        build_reference(candidate, symbol_id, :high, :active_record, receiver_type, place)
      end

      # A route helper call has no receiver at all (`post_path(id)`, not
      # `SomeReceiver.post_path`) -- only tried once every receiver-based
      # path has already found nothing, since a bare method name always
      # tries lexical/self resolution first.
      def resolve_route_helper(candidate, place)
        return nil unless @route_registry && candidate.receiver.nil?

        helper = @route_registry.find_by_method_name(candidate.name)
        return nil unless helper

        symbol_id = Index::SymbolId.new(kind: :route_helper, owner: nil, name: helper.name, discriminator: nil)
        build_reference(candidate, symbol_id, :high, :route_helper, nil, place)
      end

      def build_reference(candidate, symbol_id, confidence, origin, receiver_type, place)
        Index::Reference.new(
          symbol_id: symbol_id, location: candidate.location, kind: candidate.kind, confidence: confidence,
          origin: origin, receiver_type: receiver_type, uri: place.uri, generation: place.generation,
          implicit_hash_value: candidate.implicit_hash_value, write: candidate.write
        )
      end
    end
  end
end
