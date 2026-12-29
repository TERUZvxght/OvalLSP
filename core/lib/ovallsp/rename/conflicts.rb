# frozen_string_literal: true

require_relative "../index/symbol_id"

module Ovallsp
  module Rename
    # What a new name would run into.
    class Conflicts
      def initialize(index:, references:, relations:)
        @index = index
        @references = references
        @relations = relations
      end

      # The range of the `def` around `at`, or nil.
      def method_around(summary, at)
        summary.declarations.select { |found| %i[instance_method singleton_method].include?(found.symbol_id.kind) }
               .map(&:location).select { |range| within?(range, at) }.max_by { |range| range[:start].values }
      end

      def within?(range, at)
        return false unless range && at

        start_at = range[:start]
        end_at = range[:end]
        line = at[:start][:line]
        return false if line < start_at[:line] || line > end_at[:line]
        return false if line == start_at[:line] && at[:start][:character] < start_at[:character]
        return false if line == end_at[:line] && at[:start][:character] > end_at[:character]

        true
      end

      # Constant/class/module: does a type by the renamed fully-qualified
      # name already exist? Method: does the owner, or anything it
      # inherits from, already declare a method by that name? A binding
      # -- local, `@ivar` or `@@cvar` -- is asked whether the new name is
      # already written on the same owner.
      #
      # **The `else` branch used to take ivars and cvars**, on the
      # reasoning that "Ruby itself allows reassigning an ivar freely".
      # It does, and that is not the question a rename asks: merging two
      # variables into one is legal Ruby that answers differently.
      #
      #   $ ruby -e 'class W; def go; @a=1; @b=2; @a+@b; end; end; p W.new.go'
      #   # => 3
      #   # ruby 3.4.10
      #
      #   $ ruby -e 'class W; def go; @b=1; @b=2; @b+@b; end; end; p W.new.go'
      #   # => 4
      #   # ruby 3.4.10
      #
      # The same paragraph also said locals have no collision to check
      # while the code beneath it sent them to a collision check, which
      # is how the ivar half went un-revisited when 0.3.0 corrected the
      # local one.
      def of(symbol_id, new_name)
        case symbol_id.kind
        when :class, :module, :constant
          constant_conflicts(symbol_id, new_name)
        when :instance_method, :singleton_method
          method_conflicts(symbol_id, new_name)
        when :local_variable, :ivar, :cvar
          binding_conflicts(symbol_id, new_name)
        else
          []
        end
      end

      private

      # **Renaming one binding onto another captures it silently**, and
      # Ruby refuses the result outright:
      #
      #   $ ruby -e '
      #   begin
      #     eval("def f(b, b); [b]; end")
      #     puts "legal"
      #   rescue SyntaxError
      #     puts "SyntaxError"
      #   end
      #   '
      #   # => SyntaxError
      #   # ruby 3.4.10
      #
      # A local's `owner` already carries its file, its enclosing owner
      # and its scope id, so the same owner *is* "the same scope" --
      # which is the whole check. Reachable in 0.3.0 because recording a
      # parameter's own binding site is what makes rename rewrite the
      # declaration.
      # `kind: symbol_id.kind`, not a hard-coded `:local_variable`: the
      # same question is the right one for an `@ivar` and a `@@cvar`, and
      # asking it under the wrong kind found nothing.
      def binding_conflicts(symbol_id, new_name)
        occupant = Index::SymbolId.new(kind: symbol_id.kind, owner: symbol_id.owner,
                                        name: new_name, discriminator: nil)
        return same_scope_conflict(new_name) if @references.references(occupant, minimum_confidence: :high).any?(&:write)
        return [] unless symbol_id.kind == :local_variable

        elsewhere_in_file(symbol_id, new_name)
      end

      def same_scope_conflict(new_name)
        [{ reason: "`#{new_name}` is already a variable here" }]
      end

      # **A local is captured by a binding in a scope it does not own.**
      # `symbol_id.owner` carries the scope id, so the check above sees
      # only the target's own frame -- and a block parameter in a nested
      # scope the target is still visible in captures it, with the file
      # still parsing:
      #
      #   $ ruby -e 'def go; total=0; [1,2].each { |x| total += x }; total; end; p go'
      #   # => 3
      #   # ruby 3.4.10
      #
      #   $ ruby -e 'def go; x=0; [1,2].each { |x| x += x }; x; end; p go'
      #   # => 0
      #   # ruby 3.4.10
      #
      # A receiverless call with no arguments is the same shape from the
      # other side -- the call becomes a read of the local:
      #
      #   $ ruby -e 'class W; def helper; 99; end; def go; total=0; total+helper; end; end; p W.new.go'
      #   # => 99
      #   # ruby 3.4.10
      #
      #   $ ruby -e 'class W; def helper; 99; end; def go; helper=0; helper+helper; end; end; p W.new.go'
      #   # => 0
      #   # ruby 3.4.10
      #
      # **The enclosing `def`, not the file.** Written file-wide first, on
      # the reasoning that a scope id carries no nesting so the file is
      # the only computable unit. Measured over 120 activesupport files,
      # renaming each `def`'s first local onto a local a *different* `def`
      # binds -- which Ruby accepts every time -- it refused **32 of 32**.
      # Rename refuses mutely, so that was the feature silently doing
      # nothing. A `def`'s declaration spans its whole body, which the
      # index already records, and a binding outside it cannot capture
      # anything inside it.
      def elsewhere_in_file(symbol_id, new_name)
        # `SymbolId#initialize` qualifies every owner, so the recorded
        # value is `::<uri>\0<owner>#<scope>` and the leading `::` comes
        # off before the uri is readable.
        uri = Index::SymbolId.bare_name(symbol_id.owner).split("\u0000", 2).first
        return [] if uri.to_s.empty?

        summary = @index.summary_for_uri(uri)
        range = enclosing_body(summary, symbol_id)
        return [] unless range

        occupied = summary.reference_candidates.any? do |candidate|
          within?(range, candidate.location) && binds_or_shadows?(candidate, new_name)
        end
        return [] unless occupied

        [{ reason: "`#{new_name}` already means something in this method" }]
      end

      # The `def` whose body contains the target's own occurrences. `nil`
      # when the target is not inside one -- a top-level local, or a file
      # whose summary has gone -- and `nil` declines rather than guessing
      # at a range.
      def enclosing_body(summary, symbol_id)
        return nil unless summary

        occurrences = @references.references(symbol_id, minimum_confidence: :high).map(&:location)
        return nil if occurrences.empty?

        summary.declarations
               .select { |declaration| %i[instance_method singleton_method].include?(declaration.symbol_id.kind) }
               .find { |declaration| occurrences.all? { |at| within?(declaration.location, at) } }
               &.location
      end

      # A binding written in this body, or a call written with **no
      # receiver and no arguments** -- the only call shape a local of the
      # same name shadows. `helper(1)` stays a call however the local is
      # named, so refusing it would be the rule reaching past what it is
      # for.
      #
      # Read from the parser's candidates rather than the resolved
      # references, because "written without a receiver" is a fact about
      # the source and the resolved form has lost it: a receiverless call
      # still carries the inferred `self` type in `receiver_type`, so
      # asking that question there answered `false` for every call.
      def binds_or_shadows?(candidate, new_name)
        return false unless candidate.name.to_s == new_name

        case candidate.kind
        when :local_variable then !candidate.write.nil? && candidate.write
        when :method_call then candidate.receiver.nil? && no_arguments?(candidate)
        else false
        end
      end

      def no_arguments?(candidate)
        arguments = candidate.arguments
        return true unless arguments

        # `keywords`, `splat` and `block` are booleans here, not lists --
        # taken from the parser's own shape rather than assumed:
        # `{positional: 0, positional_locations: [], splat: false,
        # keywords: false, block: false}`.
        arguments[:positional].to_i.zero? && !arguments[:keywords] && !arguments[:splat] && !arguments[:block]
      end

      def constant_conflicts(symbol_id, new_name)
        namespace = symbol_id.name.to_s.sub(/[^:]+\z/, "")
        candidate_full_name = "#{namespace}#{new_name}"
        return [] unless @index.resolve_type_name(candidate_full_name) == candidate_full_name

        [{ reason: "a type named `#{candidate_full_name}` already exists" }]
      end

      # A method of the new name on the same chain, wherever on it, would
      # override this one or be overridden by it.
      #
      #   $ ruby -e 'class B; def shared; "base"; end; end; class C < B; def shared; "own"; end; end; p C.new.shared'
      #   # => "own"
      #   # ruby 3.4.10
      def method_conflicts(symbol_id, new_name)
        owner = @index.method_owners(new_name, kind: symbol_id.kind)
                      .find { |other| other == symbol_id.owner || @relations.related?(symbol_id.owner, other) }
        return [] unless owner
        return [{ reason: "`#{new_name}` is already declared by `#{plain(owner)}`" }] if owner == symbol_id.owner

        [{ reason: "`#{new_name}` is already declared by `#{plain(owner)}`, on the same inheritance chain as `#{plain(symbol_id.owner)}`" }]
      end

      def plain(owner) = Index::SymbolId.bare_name(owner)
    end
  end
end
