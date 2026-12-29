# frozen_string_literal: true

require "set"
require_relative "../types"
require_relative "../index/symbol_id"

module Ovallsp
  module Semantic
    # One resolved candidate for a method lookup.
    #
    # - symbol_id: the declaring method's SymbolId (owner is the ancestor
    #   that actually defines it, which may differ from the receiver
    #   type itself).
    # - declarations: [[uri, Declaration], ...] — every source occurrence
    #   (a reopened class contributes more than one).
    # - owner: the declaring type's canonical name (same as symbol_id.owner,
    #   surfaced directly since callers building a definition/hover result
    #   usually want this without unpacking symbol_id).
    # - visibility: :public/:private/:protected/nil, from the declaration.
    # - lookup_rank: position in the receiver type's ancestor chain (0 =
    #   the type itself) — the candidate with the lowest rank is the one
    #   an actual method call would invoke; #resolve returns every match
    #   found along the chain, not just the first, so a shadowed
    #   superclass method stays inspectable (docs/design/tasks/009-method-hierarchy-and-lookup.md
    #   "definitionは候補集合を返してよい").
    # - conditional: true if this method name isn't available on every
    #   member of a Union receiver (only meaningful when the query was
    #   made against a Union; always false for a single Nominal receiver).
    # - origin: how the declaring ancestor entered the chain — :self,
    #   :prepend, :include, :extend, :superclass, :default, or
    #   :class_object (the Class/Module tail of a singleton chain --
    #   `Diagnostics::Engine` declines to judge argument counts against
    #   one of those, since the workspace did not state it).
    MethodCandidate = Data.define(:symbol_id, :declarations, :owner, :visibility, :lookup_rank, :conditional, :origin)
    CompletionCandidate = Data.define(:name, :parameters)

    # Resolves method-call candidates and completion lists from a receiver
    # Types value, combining Semantic::HierarchyIndex (ancestor order) with
    # WorkspaceIndex (where methods are actually declared). Deliberately a
    # separate class from HierarchyIndex — "building the hierarchy" and
    # "querying methods against it" are different responsibilities
    # (docs/design/tasks/009-method-hierarchy-and-lookup.md).
    #
    # `context` (a Hash) recognizes two keys, both optional:
    #   - `singleton:` (default false) — look up class/singleton methods
    #     instead of instance methods (`extend`/`def self.`/`class << self`).
    #   - `implicit_self:` (default false) — true for a bare, receiver-less
    #     call from inside the type's own body (`foo` instead of `x.foo`),
    #     where private methods are legitimately callable; anything else
    #     (an explicit receiver, or unknown) excludes private methods from
    #     #complete's results (docs/design/tasks/009-method-hierarchy-and-lookup.md
    #     "private methodを不正な明示receiver候補として上位表示しない").
    class MethodResolver
      def initialize(workspace_index:, hierarchy_index:, gem_index: GemIndex.empty)
        @workspace_index = workspace_index
        @hierarchy_index = hierarchy_index
        # 024.R7. Not held here: `HierarchyIndex` owns the index because
        # rooting a chain is its job, and two objects holding their own
        # copy of one fact is two places that must agree. The argument
        # is accepted and installed there so `AnalysisStack.build` reads
        # the same way for both.
        hierarchy_index.gem_index = gem_index unless gem_index.nil?
      end

      attr_reader :hierarchy_index

      # What a name is another name for. `overridden` is whether something
      # nearer the receiver than where the alias was written has a method of
      # that name too, which the alias does not mean.
      AliasTarget = Data.define(:name, :rank, :overridden)

      # What `name` was aliased from, somewhere in the receiver's ancestry.
      def alias_target(receiver_type, name, singleton: false)
        nominal = base_nominal(receiver_type)
        nominal && chain_alias_target(@hierarchy_index.ancestors(nominal.name, singleton: singleton), name.to_s, singleton)
      end

      # A link nothing outside the workspace could have added methods to
      # unseen -- `Object` and its own ancestors aside, which every class
      # has and which would otherwise leave nothing to say about any.
      def own_or_root?(entry, signatures)
        %w[Object Kernel BasicObject].include?(Index::SymbolId.bare_name(entry.name)) ||
          gem_index.knows?(entry.name) || !signatures.declared_elsewhere?(entry.name)
      end

      # What is known of the installed gems: `:none` read, `:loading`,
      # `:partial` when some could not be found, `:complete`.
      attr_writer :library_state

      # Part of the project is an extension written in C, whose methods no
      # Ruby file shows.
      attr_accessor :compiled_workspace

      def library_state = @library_state || :none

      def gem_index = @hierarchy_index.gem_index

      # The ancestor chain a lookup on this receiver walks, as
      # `[owner_name, singleton?]` pairs -- the second element being which
      # *side* of that owner to ask, which is not the same question as the
      # side of the walk (`AncestorEntry#declaration_kind`: a class object
      # is an instance of `Class`, so the tail of a singleton chain is
      # asked for instance methods).
      #
      # Exposed because `QueryService#members_of` needs the same chain for
      # its signature source and had none: it asked RBS about the
      # receiver's own name only, so an inherited signature was never
      # offered. Rather than hand that service a second reference to the
      # hierarchy index, the object that already owns it answers.
      def lookup_owners(receiver_type, singleton: false)
        nominal = base_nominal(receiver_type)
        return [] unless nominal

        owners = @hierarchy_index.ancestors(nominal.name, singleton: singleton).filter_map do |entry|
          next unless entry.identified?

          [entry.name, entry.declaration_kind(singleton: singleton) == :singleton_method]
        end
        # A module's own chain ends with it; whatever its methods run on is
        # an object of some class.
        singleton || !@hierarchy_index.module?(nominal.name) ? owners : (owners + EVERY_OBJECT).uniq
      end

      EVERY_OBJECT = %w[Object Kernel BasicObject].map { |name| [name, false].freeze }.freeze
      private_constant :EVERY_OBJECT

      # All candidates named `name` reachable from `receiver_type`, in
      # ancestor order, deduplicated by declaring symbol. For a Union
      # receiver, a candidate not present on every member is marked
      # `conditional: true` rather than omitted — diagnostics/definition
      # callers decide what to do with a conditional candidate; this
      # layer never silently drops one.
      # The same question as `#resolve`, answered in three states instead
      # of a list whose emptiness means two different things.
      #
      # **The default is `unknown`, and that inversion is the point.**
      # `#resolve` answers `[]` both for "the workspace does not declare
      # this" and for "I could not look at all", and every consumer then
      # assumes absence and subtracts the ways of not knowing it has
      # heard about. 0.2.6 added four such subtractions to
      # `Diagnostics::Engine`, one per review round, each after a false
      # report on code that runs. With the default the other way round, a
      # way of not knowing that nobody has thought of yet produces
      # silence.
      #
      # This resolver rules out only what it can see: a receiver that is
      # not a class, and an ancestor chain with a link it could not
      # identify. RBS, the Runtime Agent, a reopened core class and a
      # surface opened by an unreadable macro are all somebody else's to
      # rule out, and until they do the answer stays `unknown`. Nothing
      # here produces `absent` yet, deliberately: `absent` is earned by
      # whoever can account for the whole surface, and moving those
      # accounts here is the rest of `037`'s C2.
      #
      # `#resolve` is untouched, so nothing changes behaviour on the
      # strength of this alone.
      # `signatures:` is passed per call rather than held. Holding it
      # meant two references to one fact -- `Server` rebuilds its
      # signature environment when the client names a root other than the
      # cwd (`024.98`), and this resolver would have had to be kept in
      # step, which is the class of defect this release is about arriving
      # inside the fix for it. The caller already has the environment.
      #
      # Its absence is not neutral: without one, nothing can be shown to
      # account for an ancestor, so this never answers `absent`. That is
      # the honest reading, and what `Diagnostics::Engine` already did by
      # returning early when it had no signatures.
      def availability(receiver_type:, name:, context: {}, signatures: nil)
        normalized, normalized_context = normalize_class_receiver(receiver_type, context)
        types = nominal_members(normalized)
        return MemberAvailability.unknown(:receiver_not_nominal) if types.empty?

        candidates = merge_candidates(types.map { |type| candidates_for_type(type, name.to_s, normalized_context) },
                                      name.to_s)
        return MemberAvailability.present(candidates) unless candidates.empty?

        reason = types.filter_map { |type| unenumerable_reason(type, normalized_context, signatures) }.first
        return MemberAvailability.unknown(reason) if reason

        # The one place `absent` is produced: every link in the chain is
        # accounted for by the workspace or by signatures, nothing on it
        # answers at call time or hides an unreadable surface, and the
        # name is not among its members. Everything that could make that
        # untrue is a reason above.
        MemberAvailability.absent
      end

      # Why this receiver's members could not be listed in full, or nil if
      # they could.
      #
      # These were `return false` lines inside
      # `Diagnostics::Engine#closed_nominal?`, each added a review round
      # at a time after a false report on working code. They belong where
      # the enumeration happens: as a reason on the answer, a reader gets
      # them without having been taught, which is the whole of `037`'s C2.
      #
      # Two of the engine's six are not here yet -- both need the
      # signature environment to say whether an ancestor is one RBS
      # declares, and this resolver is not given one. They move when it
      # is.
      def unenumerable_reason(type, context, signatures)
        singleton = context[:singleton] == true
        entries = @hierarchy_index.ancestors(type.name, singleton: singleton)

        # `Diagnostics::Engine#closed_nominal?` opened with
        # `return false if entries.empty?`, and that line cannot fire: a
        # chain always contains at least the receiver itself, for a name
        # nothing declares and for the empty string alike, in both
        # singleton and instance modes. It is not carried here.
        # docs/CODE_DISCIPLINE.md: a guard no input can reach is the same defect as an
        # untested one.
        #
        # Always the *instance* chain, even for a singleton lookup: a
        # singleton chain ends at the class itself and never reaches
        # BasicObject, so asking it directly would call every `Foo.bar`
        # unenumerable and silence everything.
        instance_entries = @hierarchy_index.ancestors(type.name, singleton: false)
        # **A module's instance chain is itself, and that is complete.**
        # `PlainMod.ancestors` is `[PlainMod]` -- no Object, no
        # BasicObject -- so requiring BasicObject called every module
        # unenumerable and nothing checked a module's class-level calls at
        # all: `PlainClass.nope_y` was reported and `PlainMod.nope_x` was
        # not, on a module whose `def self.` methods this engine knows
        # (`024.106`). Ruby raises `NoMethodError` for both.
        if library_state == :loading && instance_entries.any? { |e| e.identified? && @workspace_index.library_type?(e.name) }
          return :gems_not_read_yet
        end
        return :ancestor_not_identified unless rooted_instance_chain?(type, instance_entries, singleton)
        # A singleton lookup depends on the instance chain too: `include`
        # puts a module there, and `included`/`extended` hooks are how a
        # module adds class methods.
        return :ancestor_not_identified if singleton && instance_entries.any? { |e| !e.identified? }
        return :ancestor_not_identified if entries.any? { |e| !e.identified? }

        return :partly_compiled if compiled_workspace && entries.any? { |e| written_here?(e.name) }
        return :responds_at_call_time if entries.any? { |e| declares_method_missing?(e, singleton) }
        return :surface_open if entries.any? { |e| open_surface?(e, singleton) }

        # An ancestor neither the workspace nor the signature environment
        # declares means the receiver's real method set could include
        # anything. Without a signature environment at all, nothing can be
        # shown to be accounted for -- so the whole chain reads as
        # unaccounted rather than as fine.
        return :ancestor_not_declared_anywhere unless entries.all? { |e| accounted_for?(e, signatures) }
        # The singleton half: `include` puts a module on the *instance*
        # chain, and `included`/`extended` hooks are how a module adds
        # class methods, so a class-level lookup depends on the instance
        # chain being accounted for too. 0.2.6 spent a review round
        # learning this -- `include Singleton` reported `.instance`
        # missing, `include Sidekiq::Worker` reported `sidekiq_options`.
        return :ancestor_not_declared_anywhere if singleton && !instance_entries.all? { |e| accounted_for?(e, signatures) }
        return :gems_not_accounted_for unless library_state == :complete ||
                                              instance_entries.all? { |e| own_or_root?(e, signatures) } ||
                                              (library_state == :none && !signatures.declared_elsewhere?(type.name))

        nil
      end

      # Whether anything can say what this link *contributes*, which is a
      # stronger question than whether it was identified.
      #
      # Without a signature environment, nothing can: the synthesised
      # `Object`/`Kernel`/`BasicObject` tail carries a kind but its
      # members live in RBS, so treating "has a kind" as accounted-for
      # made a bare resolver answer `absent` for every method on every
      # class -- `Widget.new.to_s` included. `Diagnostics::Engine` has the
      # same hole in `#ancestor_known?` and never meets it, because
      # `#unknown_method_findings` returns before asking when there is no
      # signature environment.
      def accounted_for?(entry, signatures)
        # 024.R7. The running application declared it, which is a
        # stronger answer than any signature file: it is what the
        # program actually loaded. Asked before the signature path
        # because a gem class RBS has never heard of is the ordinary
        # case and the one this exists for.
        return true if entry.identified? && gem_index.knows?(entry.name)

        return false if signatures.nil?
        # **Before the `entry.kind` shortcut, not after it.** The workspace
        # knowing that `App::Key` is a class does not say what `App::Key`
        # *contributes* -- and when the only place its members are declared
        # is an RBS whose build raised, nothing does. One unresolvable
        # `include` in a project's own signature file therefore reported
        # every method of that class as missing, naming the class whose sig
        # declares them (`024.223`).
        #
        # `nil` is that case and only that case: `#declares?` answers it
        # for a type RBS *does* declare and could not build, so a type it
        # has never heard of comes back `false` and keeps the answer
        # below.
        # `#declared_outside_stdlib?`, not `#declares?` (`024.321`). A
        # stdlib library may be answered *from* and not judged *against*:
        # RBS cannot express an `included` hook, so `include Singleton`
        # would make `.instance` a reported typo -- which is the report
        # 0.2.6 fixed, arriving again by a different door.
        declared = signatures.declared_outside_stdlib?(entry.name)
        return false if declared.nil?
        return true if entry.kind

        declared
      end

      # Whether the chain ends where Ruby ends it: at `::BasicObject`.
      #
      # **0.2.10 tried to make a module an exception and rolled it back.**
      # `PlainMod.ancestors` is `[PlainMod]`, so the sentinel can never
      # fire for one, and `024.106`'s second half -- nothing checks a
      # module's class-level calls -- is real. But "the workspace declares
      # this name a module" is not the completeness proof the sentinel is:
      # a module reopened *anywhere*, however partially, then read as
      # fully enumerable. `module Rails` reopened by two generator files
      # was enough to report `Rails.application`, `Rails.env`,
      # `Rails.logger`, `Rails.root` and four more as missing.
      #
      # Measured by a `drive` round over 261 files of actioncable,
      # activejob, activemodel and this repository's own `core/lib`, with
      # `unresolved-constant` identical at 1,780 as the control:
      # **41 findings added, 0 removed, and every one of the 41 false** --
      # including two about code this release itself added. A rule that
      # buys no true report for 41 false ones is not a rule to refine.
      # `024.106`'s second half is open again and records what a real
      # completeness proof for a module would have to be.
      def rooted_instance_chain?(type, instance_entries, singleton)
        # A module's own chain ends at itself, and what may be called on
        # the module object is what `Module` has.
        return true if singleton && @hierarchy_index.module?(type.name)

        # `#identified?` first: an edge nobody resolved is certainly not
        # `::BasicObject`, and asking it for a name now raises rather
        # than answering `nil`. This reader was the third one holding
        # that assumption, and the one no guard had been added to --
        # which is the whole of `024.80`: two guards existed because the
        # bug had been found twice, and the third site was waiting.
        instance_entries.any? { |e| e.identified? && Index::SymbolId.qualify_owner(e.name) == "::BasicObject" }
      end

      # **The side matters.** `def self.method_missing` answers class-level
      # calls and `def method_missing` answers instance ones, and this
      # asked for instance methods whichever side the lookup was on -- so
      # a class answering `CWithMM.anything` through
      # `def self.method_missing` was judged closed and every call it
      # handles was reported (`024.116`). Ruby returns `:mm`.
      def declares_method_missing?(entry, singleton)
        # 024.R7: the running application knows, and a gem class that
        # defines one answers to names no enumeration can list. Asked
        # first because the workspace has no record of a gem's methods
        # at all, so its answer here is `false` for the wrong reason.
        return true if entry.identified? && gem_index.defines_method_missing?(entry.name)

        @workspace_index.method_symbol_ids(entry.name, kind: side_of(entry, singleton))
                        .any? { |sid| sid.name == "method_missing" }
      end

      # `extend M` puts M's *instance* methods on the class-level chain,
      # so a link reached that way is asked about the other side.
      # **Deliberately not `#side_of`, and this is the one place the two
      # questions come apart.** `#declares_method_missing?` asks whether a
      # link *declares* a named method, so it must ask the side the
      # declaration is on. This asks whether a link's surface is
      # *unbounded*, and for the `Class`/`Module`/`Object`/`Kernel`/
      # `BasicObject` tail the true answer collapses the whole workspace:
      # those five are on every class's singleton chain, so one bare
      # `alias_method` in a `core_ext` file would make every `Foo.bar`
      # unknowable. Measured: constant-receiver findings 117 -> 0 over
      # 1,659 files, with a real latent `NoMethodError` among the losses.
      #
      # So it asks the narrower question, which is wrong in the safe
      # direction, and `024.110` records what a real fix has to
      # distinguish -- "I could not read *this class's* body" from "I
      # could not read `Module`'s". Written out here rather than left as
      # a difference a reader has to notice, because three rounds in a
      # row found one of these two call sites hand-rolling the side.
      # **Not a link the workspace wrote.** `Class`, `Module`, `Object`,
      # `Kernel` and `BasicObject` are in *every* class's chain, so
      # reading their open surface makes one bare `alias_method` in a
      # `core_ext` file say "I cannot enumerate" about every class in the
      # workspace. Measured over 1,659 files of 16 gems: constant-receiver
      # `unknown-method` findings 117 -> 0, one real latent
      # `NoMethodError` among the losses (`024.110`).
      #
      # A reopening of `Module` *is* real, and a method it defines really
      # would be reachable from `Widget`. What the exclusion trades is
      # that truth for a check that can run at all in a workspace with a
      # `core_ext` directory, which is most Rails applications. The
      # narrower claim it leaves standing is the one that matters and the
      # one D2 is about: **the owner whose own body could not be read is
      # declined about, and only that owner.**
      def synthesised_link?(entry) = entry.synthesised?

      # `HOOK_RELATIONS`: an `included`/`prepended` hook runs when the
      # module is *included* or *prepended*, and not when it is extended.
      # A class that only `extend`s such a module gets nothing from the
      # hook, so the surface it opened says nothing about that class --
      # and reading it flatly declined about every class-level call there
      # (`concurrent-ruby/promises.rb:47 extend ReInclude`).
      HOOK_RELATIONS = %i[include prepend].freeze

      def open_surface?(entry, singleton)
        return false if synthesised_link?(entry)

        return true if HOOK_RELATIONS.include?(entry.origin) &&
                       @workspace_index.open_surface?(entry.name, kind: :included_hook)

        @workspace_index.open_surface?(entry.name, singleton: entry.origin == :extend ? false : singleton)
      end

      # Whether an ancestor's own source leaves open what it answers.
      def unreadable?(entry, singleton)
        !entry.identified? || declares_method_missing?(entry, singleton) || open_surface?(entry, singleton)
      end
      public :unreadable?

      # **Which side of a link this chain actually reaches**, asked in one
      # place because three review rounds in a row found one of its two
      # readers hand-rolling it and getting it wrong. `extend M` puts M's
      # *instance* methods on a class-level chain, and so does the
      # `Class`/`Module`/`Object`/`Kernel`/`BasicObject` tail -- both
      # readers had `origin == :extend` written out, so a workspace
      # `class Object; def method_missing` was asked for a singleton
      # method and missed, and `Widget.nope` was reported on code Ruby
      # answers.
      #
      # `AncestorEntry#declaration_kind` already knew: its
      # `INSTANCE_SIDE_ORIGINS` is `%i[extend class_object]`. The rule was
      # not missing, it was copied. docs/REVIEW_LOOP.md's same-place rule asks for a
      # countermeasure rather than a third hand-fix, and this is it: both
      # readers call the value that owns the question.
      def side_of(entry, singleton)
        entry.declaration_kind(singleton: singleton)
      end

      def resolve(receiver_type:, name:, context: {})
        method_name = name.to_s
        receiver_type, context = normalize_class_receiver(receiver_type, context)
        types = nominal_members(receiver_type)
        return [] if types.empty?

        per_type = types.map { |type| candidates_for_type(type, method_name, context) }
        merge_candidates(per_type, method_name)
      end

      # Every distinct method name starting with `prefix` reachable from
      # `receiver_type`, across its full ancestor chain, respecting
      # visibility. Conditional (Union, not-on-every-member) names sort
      # after unconditional ones. All of them: a list cut short is one the
      # editor filters as if it were whole.
      def complete(receiver_type:, prefix:, context: {})
        receiver_type, context = normalize_class_receiver(receiver_type, context)
        types = nominal_members(receiver_type)
        return [] if types.empty?

        per_type_names = types.map { |type| names_for_type(type, prefix, context) }
        merge_names(per_type_names)
      end

      private

      def written_here?(name) = !@workspace_index.type_kind(name).nil? && !@workspace_index.library_type?(name)

      # `ClassOf[X]` is this engine's representation of the class object
      # itself -- what a bare constant evaluates to, and what `self` is
      # inside `class << self`. Looking a method up on it means looking at
      # X's *singleton* chain.
      #
      # Without this, a class receiver reached `nominal_members`, matched
      # nothing (it is a Generic, not a Nominal), and returned [] -- so
      # `Widget.` offered no `def self.` methods and no completion at all.
      # An explicit `singleton: true` from the caller still wins, so the
      # `class << self` path that already passed one is unaffected.
      # `Types.class_object?` is the one place that knows what a class
      # object *is*; this keeps the `(type, context)` shape its callers
      # expect. `024.43` found two lookups that never made this move at
      # all -- see `Types.class_object_lookup` for the pair of them.
      def normalize_class_receiver(receiver_type, context)
        return [receiver_type, context] unless Types.class_object?(receiver_type)

        [receiver_type.type_arg, context.merge(singleton: true)]
      end

      # A `Generic` receiver over a *real* class is read as that class:
      # `Hash[Unknown]`'s own methods live on `Hash`, exactly as `{}`'s do.
      # Without this, a container receiver reached here and matched
      # nothing, so a *workspace-declared* method on a reopened container
      # class was invisible to definition and completion, while the same
      # class reached as a plain Nominal found it. RBS-backed members were
      # never affected -- QueryService unwraps a Generic on its own for the
      # signature paths -- so the gap was specifically the workspace's own
      # declarations.
      #
      # `Types::INTERNAL_GENERIC_NAMES` are excluded because they name a
      # shape, not a class -- `Relation[User]` is not an instance of
      # anything called `Relation`. A member this returns nil for is
      # dropped, which for a Union also keeps it out of the
      # every-member-has-it count: a shape nobody can look a method up on
      # is not evidence that the method is conditional, and treating it as
      # evidence lowered the reference's confidence below what Find
      # References and Rename accept, dropping real call sites silently.
      def nominal_members(type)
        case type
        when Types::Union then type.members.filter_map { |m| base_nominal(m) }
        else Array(base_nominal(type))
        end
      end

      def base_nominal(type) = Types.base_nominal(type)

      # Asked for the same few hundred names again and again while a class
      # is being read, so kept until an index changes.
      def candidates_for_type(nominal, method_name, context)
        singleton = context[:singleton] == true
        now = [@workspace_index.generation, @hierarchy_index.generation, gem_index]
        held = @candidates
        held = @candidates = [now, {}] unless held && held.first == now
        held.last[[nominal.name, method_name, singleton]] ||= find_candidates(nominal, method_name, singleton).freeze
      end

      def find_candidates(nominal, method_name, singleton)
        entries = @hierarchy_index.ancestors(nominal.name, singleton: singleton)

        found = entries.each_with_index.filter_map do |entry, rank|
          build_candidate(entry, method_name, singleton, rank)
        end
        return found unless found.empty?

        # **An alias is recorded on one ancestor and its target lives on
        # another.** `#resolve_alias` is asked of a single entry, so an
        # `alias safe_escape escape` on `Page` resolved to `escape` and
        # then looked for `Page#escape`, which does not exist when
        # `escape` comes from an included module. Nothing carried the
        # resolved name back to the rest of the chain (`024.238`).
        #
        # Only when the ordinary pass found nothing, so this can add an
        # answer where there was none and cannot change one that was
        # already given.
        target = chain_alias_target(entries, method_name, singleton)
        return [] unless target

        entries.each_with_index.drop(target.rank).filter_map do |entry, rank|
          build_candidate(entry, target.name, singleton, rank, followed: true)
        end
      end

      # `followed` where the name is what its aliases already led to.
      def build_candidate(entry, method_name, singleton, rank, followed: false)
        # A nameless entry is what `HierarchyIndex` records for a parent it
        # cannot identify -- `class Foo < <expression>`, or a name that
        # only resolves by substituting a different class. It names no
        # owner, so it can declare nothing, and asking anyway is not
        # merely useless: `SymbolId`'s owner would be nil, which is the
        # key a *top-level* `def` is recorded under. Every class with an
        # unknown parent inherited every top-level method in the
        # workspace. Ruby's own `un.rb` defines a top-level `mv`, and
        # `rubygems/package_task.rb`'s `mv gem_file, ".."` was reported as
        # passing two arguments to a method that takes none.
        return nil unless entry.identified?

        kind = symbol_kind_for(entry, singleton)
        resolved_name = followed ? method_name : resolve_alias(entry.name, method_name, kind)
        symbol_id = Index::SymbolId.new(kind: kind, owner: entry.name, name: resolved_name, discriminator: nil)
        decls = @workspace_index.declarations_with_uri(symbol_id)
        return gem_candidate(entry, resolved_name, symbol_id, rank) if decls.empty?

        MethodCandidate.new(
          symbol_id: symbol_id, declarations: decls, owner: entry.name,
          visibility: decls.first[1].visibility, lookup_rank: rank, conditional: false, origin: entry.origin
        )
      end

      # 024.R7's other half, and the one that decides whether any of it
      # is shippable. Making a gem class *closed* without also knowing
      # its methods turns every correct call on a gem into a report --
      # so the same index that roots the chain answers what is on it.
      #
      # **No declarations, deliberately.** The running application knows
      # the name exists; it does not tell us where it is written, and
      # inventing a location would give go-to-definition somewhere to
      # jump that is not the method. Every reader that wants a location
      # already handles a candidate with none.
      def gem_candidate(entry, method_name, symbol_id, rank)
        return nil unless entry.identified?

        if symbol_id.kind == :singleton_method
          return nil unless gem_index.singleton_methods(entry.name).include?(method_name.to_s)

          visibility = :public
        else
          # **Private and protected included**: a receiverless call may
          # legally reach an inherited private method, and the Agent
          # sends only `instance_methods(false)` -- the public and
          # protected set -- so `process_action` on an ActionController
          # subclass was reported as a method that does not exist, on
          # correct code.
          #
          # Labelled rather than merged. The candidate carries the
          # visibility it was found under, the way a workspace
          # declaration's does one branch up, so a reader that has to
          # tell them apart has the field; and `#method_names_for_owner`
          # -- what completion after a dot reads -- still asks only for
          # the public set, so nothing private is offered there.
          visibility = gem_index.instance_method_visibility(entry.name, method_name)
          return nil unless visibility
        end

        MethodCandidate.new(
          symbol_id: symbol_id, declarations: [], owner: entry.name,
          visibility: visibility, lookup_rank: rank, conditional: false, origin: entry.origin
        )
      end

      # `extend M` surfaces M's *instance* methods (ordinary `def foo`,
      # declared with kind: :instance_method wherever M itself is
      # written) into the receiver's singleton lookup — the module body
      # doesn't use any special singleton syntax for this to work, so the
      # declaration kind to search for at an :extend-origin ancestor is
      # :instance_method even while the overall traversal is in singleton
      # mode -- and so does :class_object, the Class/Module tail, because
      # a class object is an *instance* of those. :self and :superclass in
      # singleton mode genuinely mean :singleton_method (`def self.foo`/
      # `class << self`). The rule lives in AncestorEntry so that this
      # file and Diagnostics::Engine cannot disagree about it; they did,
      # and both copies were wrong for the tail.
      def symbol_kind_for(entry, singleton) = entry.declaration_kind(singleton: singleton)

      # The method an alias is another name for, or nil where no ancestor
      # aliases this name. Nearest wins because Ruby binds an alias at the
      # point it is written, so a subclass's alias shadows one further up --
      # and for the same reason what it names is looked for from there on:
      # `alias_method :parse_context, :options` under a parent that has
      # `alias_method :options, :parse_context` is the parent's
      # `parse_context`, not its own.
      #
      # And `alias_method :plainly, :weigh` before `alias_method :weigh,
      # :or_nil` is what `weigh` was until then.
      #
      # Nil too where the names only lead back to each other. An alias of
      # the name itself is passed over: it says nothing.
      def chain_alias_target(entries, method_name, singleton)
        name = method_name
        rank = 0
        followed = Set.new
        fact = nil
        while (found = nearest_alias(entries, name, singleton, rank, before: fact))
          fact, at = found
          break if !followed.empty? && (rank..at).any? { |index| declares?(entries[index], name, singleton) }
          return nil unless followed.add?([name, at])

          name = fact.old_name
          rank = at
        end
        return nil if followed.empty?

        nearer = entries.first(rank)
        AliasTarget.new(name: name, rank: rank, overridden: nearer.any? { |entry| declares?(entry, name, singleton) })
      end

      def nearest_alias(entries, name, singleton, from, before: nil)
        (from...entries.size).each do |rank|
          next unless entries[rank].identified?

          fact = @hierarchy_index.aliases(entries[rank].name).take_while { |f| !f.equal?(before) }
                                 .find { |f| f.new_name == name && f.singleton == singleton && f.old_name != name }
          return [fact, rank] if fact
        end
        nil
      end

      def declares?(entry, name, singleton)
        entry.identified? && !declared_method(entry.name, symbol_kind_for(entry, singleton), name).nil?
      end

      # A single level of `alias`/`alias_method` indirection: if `owner`
      # doesn't declare `method_name` directly but *does* record an alias
      # from it to some `old_name`, resolve that instead. Real Ruby binds
      # an alias to whatever `old_name` means at the moment of the
      # `alias` statement, which could itself involve further chasing
      # through the ancestor chain — this covers the common case (the
      # aliased method is declared directly in the same class body, or
      # inherited under the same simple name) without implementing that
      # full generality.
      def resolve_alias(owner, method_name, kind)
        singleton = kind == :singleton_method
        fact = @hierarchy_index.aliases(owner).find { |f| f.new_name == method_name && f.singleton == singleton }
        fact ? fact.old_name : method_name
      end

      def merge_candidates(per_type, method_name)
        return per_type.first || [] if per_type.size <= 1

        present_count = per_type.count { |candidates| candidates.any? { |c| c.symbol_id.name == method_name } }
        conditional = present_count < per_type.size

        per_type.flatten.group_by(&:symbol_id).map { |_, group| group.first.with(conditional: conditional) }
                .sort_by(&:lookup_rank)
      end

      OFFERABLE_PARAMETER_KINDS = %i[required optional keyword keyword_optional].freeze
      KEYWORD_PARAMETER_KINDS = %i[keyword keyword_optional].freeze

      def extract_parameters(declaration)
        return nil unless declaration

        named, others = Array(declaration.parameters).partition { |parameter| OFFERABLE_PARAMETER_KINDS.include?(parameter.kind) }
        # `*args` alone: it takes something, and nothing says what.
        return :unknown_arity if named.empty? && others.any? { |parameter| parameter.kind != :block }

        named.map { |parameter| [parameter.name, KEYWORD_PARAMETER_KINDS.include?(parameter.kind)] }
      end

      def names_for_type(nominal, prefix, context)
        singleton = context[:singleton] == true
        explicit_receiver = context[:implicit_self] != true
        entries = @hierarchy_index.ancestors(nominal.name, singleton: singleton)

        seen = {}
        entries.each do |entry|
          next unless entry.identified?
          next if context[:workspace_only] && @workspace_index.library_type?(entry.name)

          kind = symbol_kind_for(entry, singleton)
          method_names_for_owner(entry.name, kind).each do |name|
            next unless name.start_with?(prefix)
            next if seen.key?(name)

            visibility = visibility_of(entry.name, kind, name)
            next if explicit_receiver && %i[private protected].include?(visibility)

            decl = declared_method(entry.name, kind, name)

            underlying = decl || alias_declaration_of(entry.name, kind, name)
            seen[name] = CompletionCandidate.new(
              name: name,
              parameters: extract_parameters(underlying)
            )
          end
        end
        seen.values
      end

      # Declared names *and* the aliases that point at them. `#resolve`
      # has followed an alias since Task 009 and `#complete` never did, so
      # hover, go-to-definition and the undefined-method check all knew
      # `aka` while completion said the name did not exist (`024.107`) --
      # one question with two answers depending which feature asked, which
      # is `024.100`'s shape and what C2 is for.
      # The one place that knows what a name's visibility is, so the
      # filter cannot be right about declarations and wrong about
      # aliases. An alias has no declaration, so the lookup read `nil` for
      # it and let a private one through -- `024.107` put aliases into
      # completion, `024.108` filtered private and protected, and neither
      # made the two meet.
      def visibility_of(owner, kind, name)
        declared_visibility(owner, kind, name) || alias_visibility_of(owner, kind, name)
      end

      def declared_method(owner, kind, name)
        @workspace_index.declarations_with_uri(
          Index::SymbolId.new(kind: kind, owner: owner, name: name, discriminator: nil)
        ).first&.last
      end

      def declared_visibility(owner, kind, name)
        declared_method(owner, kind, name)&.visibility
      end

      def alias_declaration_of(owner, kind, name)
        singleton = kind == :singleton_method
        fact = @hierarchy_index.aliases(owner).find { |f| f.singleton == singleton && f.new_name == name }
        return nil unless fact

        declared_method(owner, kind, fact.old_name)
      end

      # The alias's own recorded visibility if `private :aka` gave it one,
      # and otherwise the visibility of the method it names -- which is
      # what Ruby gives an alias at the moment it is made. Nil when the
      # name is not an alias of this owner at all, so `#visibility_of` can
      # tell "no answer here" from `:public`.
      def alias_visibility_of(owner, kind, name)
        singleton = kind == :singleton_method
        fact = @hierarchy_index.aliases(owner).find { |f| f.singleton == singleton && f.new_name == name }
        return nil unless fact

        fact.visibility || declared_visibility(owner, kind, fact.old_name) || :public
      end

      # 024.R7 and 024.87: the gem's own names as well as the
      # workspace's. `#build_candidate` already answers a gem method
      # when asked about one by name; this is the same knowledge read
      # the other way, for completion -- without it a receiver whose
      # whole chain is a gem's offers nothing, which is what
      # `Post.where(...).order(:id).` did while hover on the same caret
      # said `Relation[Post]`.
      def method_names_for_owner(owner, kind)
        declared = @workspace_index.method_symbol_ids(owner, kind: kind).map(&:name)
        declared += (kind == :singleton_method ? gem_index.singleton_methods(owner)
                                               : gem_index.instance_methods(owner)).to_a
        aliases = @hierarchy_index.aliases(owner)
                                  .select { |fact| fact.singleton == (kind == :singleton_method) }
                                  .map(&:new_name)
        (declared + aliases).uniq
      end

      def merge_names(per_type_names)
        total = per_type_names.size
        counts = Hash.new(0)
        by_name = {}
        per_type_names.each do |list|
          list.each do |item|
            name = item.respond_to?(:name) ? item.name : (item.is_a?(Hash) ? item[:name] : item)
            params = item.respond_to?(:parameters) ? item.parameters : (item.is_a?(Hash) ? item[:parameters] : [])
            counts[name] += 1
            by_name[name] ||= { name: name, parameters: params }
          end
        end

        by_name.map do |name, info|
          { name: name, conditional: counts[name] < total, parameters: info[:parameters] }
        end.sort_by { |result| [result[:conditional] ? 1 : 0, result[:name]] }
      end
    end
  end
end
