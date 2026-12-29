# frozen_string_literal: true

module Ovallsp
  # MVP subset of the type lattice in docs/design/docs/03-semantic-engine.md
  # section 2.4. Method body summaries, RBS, and blocks are still out of
  # scope: Unknown (no information yet), nil, a Nominal class reference,
  # Union for branch merges, and (since Task 007) Generic for the built-in
  # Active Record Relation[T]/CollectionProxy[T] shapes.
  module Types
    # No information is available yet; more evidence could still narrow it.
    # Distinct from a resolved-but-unrepresentable type (which this
    # implementation doesn't need yet, so it isn't modeled).
    class Unknown
      def to_s
        "Unknown"
      end
    end
    UNKNOWN = Unknown.new.freeze

    # Unknown to everybody who asks, and not yet the last word: what a
    # method answers while it is still being read. A union drops it, since
    # whatever else is in there is what is known so far.
    PENDING = Unknown.new.freeze

    class NilType
      def to_s
        "nil"
      end
    end
    NIL = NilType.new.freeze

    # The type of an expression that never produces a value: `return`,
    # `raise`, `break`. Internal to the evaluator -- `join` drops it, and it
    # is never recorded, returned or stored in an environment.
    class Never
      def to_s = "Never"
    end
    NEVER = Never.new.freeze

    # A concrete class/module reference, e.g. Nominal("User").
    #
    # `rooted` says the name is absolute: it came from a literal or from a
    # signature, so it names the top-level class whatever namespace the
    # expression is written in. It sits *beside* the name rather than in it,
    # because every reader compares and prints the bare spelling; only the
    # readers that look the class up need to know, and they ask
    # `lookup_name`. Two nominals of one name are one type either way.
    #
    # `literal` is set on a declared type that is one value rather than a
    # class -- the `0` in `rand: (0) -> Float` -- and is likewise no part
    # of what makes two types equal.
    Nominal = Data.define(:name, :rooted, :literal) do
      def initialize(name:, rooted: false, literal: nil) = super

      def to_s = name

      def lookup_name = rooted ? "::#{name.delete_prefix('::')}" : name

      def ==(other) = other.is_a?(Nominal) && other.name == name

      alias_method :eql?, :==

      def hash = name.hash
    end

    # A generic container, e.g. Array[Integer], Hash[Symbol, String],
    # Relation[Order].
    #
    # `type_arg` is the last argument -- the element of an Array and the
    # value of a Hash -- which is what every one-parameter shape means by it.
    #
    # `elements` is what a *literal* additionally says: an Array of types for
    # a tuple (`[1, "a"]`), a Hash of name => type for a record
    # (`{a: 1}`). It refines `x[0]`, `h[:a]` and multiple assignment and
    # takes no part in equality, so `[1]` and `[2]` stay one type.
    Generic = Data.define(:name, :type_args, :elements, :rooted) do
      def initialize(name:, type_args: nil, type_arg: nil, elements: nil, rooted: false)
        args = type_args || [type_arg || UNKNOWN]
        args = [UNKNOWN] if args.empty? || args.all?(Unknown)
        super(name: name, type_args: args.freeze, elements: elements, rooted: rooted)
      end

      def type_arg = type_args.last

      def to_s = "#{name}[#{type_args.join(', ')}]"

      def lookup_name = rooted ? "::#{name.delete_prefix('::')}" : name

      def ==(other) = other.is_a?(Generic) && other.name == name && other.type_args == type_args

      alias_method :eql?, :==

      def hash = [name, type_args].hash
    end

    # Generic names that stand for a *shape* this engine models rather than
    # a class anyone declares: `ClassOf[X]` is X's class object, and
    # Relation/CollectionProxy are the Active Record collection shapes.
    # Anything that would otherwise read a Generic's name as a class has to
    # exclude these -- a workspace is perfectly likely to contain its own
    # `Relation`, and resolving into it would be resolving into a class the
    # value has nothing to do with.
    INTERNAL_GENERIC_NAMES = %w[ClassOf Relation CollectionProxy].freeze

    # A class-object receiver, split into the thing to look a member up
    # on and whether that lookup is a singleton one.
    #
    # `String.new` types as `ClassOf[String]`, and a lookup that does not
    # make this move asks about a class literally named `ClassOf`. Three
    # readers were making it by hand — `MethodResolver#normalize_class_receiver`,
    # `QueryService#add_active_record_api_members` and the RBS member
    # lookup completion reads — and two more were not: the RBS signature
    # lookup and `QueryService#signature_definition_locations`, so every
    # `String.new(`, `File.read(`, `Integer.sqrt(` answered nothing in
    # signature help, hover and go to definition alike (`024.43`).
    #
    # Those two now reach it through `QueryService#rbs_lookup_chains`,
    # and completion through `#rbs_owner_chains`; both call this. The
    # methods that used to call it directly are named by shape rather
    # than by name here, because the names have already changed once and
    # a comment naming a method that no longer exists is what `024.43`'s
    # own review round found (`0.2.16`).
    #
    # A module function the readers call, rather than the move being
    # pushed into `#each_nominal`: that would fan it out to seven call
    # sites including the model-membership paths, and moving a rule to
    # where the value is produced is what `024.47` had to roll back.
    #
    # An explicit `singleton: true` from a caller still wins, so a
    # `class << self` path that already passes one is unaffected.
    def self.class_object_lookup(receiver_type, singleton: false)
      return [receiver_type, singleton] unless class_object?(receiver_type)

      [receiver_type.type_arg, true]
    end

    def self.class_object?(type) = type.is_a?(Generic) && type.name == "ClassOf"

    # The other direction: the class object *of* a type.
    # `class_object_lookup` above is the one place that knows how to take
    # a `ClassOf` apart, and this is the one place that knows how to build
    # one -- the wrap was written out by hand at five sites, and `024.85`
    # adds readers that have to agree with `#locate_in_def`'s about a
    # value they hand to each other.
    #
    # Deliberately *not* idempotent, because the operation is not:
    # `W.class` is `Class`, not `W`. A caller that means "the class object
    # this frame already denotes" asks `class_object?` first -- see
    # `LocalInferencer#enclosing_class_object`.
    def self.class_object(type) = Generic.new(name: "ClassOf", type_arg: type)

    # `#class` is the one call whose result this engine already has an
    # exact type for -- `ClassOf[T]` is what a class object *is* here.
    # Left to RBS it resolves to `Class`, which is true and useless: every
    # workspace class method reached through `record.class` was then
    # reported unknown, and completion after `x.class.` offered `Class`'s
    # members rather than the class's own. `024.46`'s first family, and
    # the one that made typing `self` unshippable in 0.2.1 --
    # `unless self.class.correct?(v)` is everyday Ruby.
    #
    # Taken from Ruby, not reasoned about:
    #
    #   $ ruby -e 'p nil.class; p 1.class; class W; end; p W.class'
    #   # => NilClass
    #   # => Integer
    #   # => Class
    #   # ruby 3.4.10
    #
    # so a class object's own `#class` is `Class` -- the operation is not
    # idempotent, which is why `class_object` above is not either.
    #
    # **Here rather than in either evaluator**, because both have to
    # answer it and a rule either one owns is a rule the other drifts
    # from -- the shape `LiteralTypes` already took after a literal added
    # to one table alone made a method *ending* in one return Unknown to
    # every caller while the same expression assigned to a local typed
    # correctly (twice).
    #
    # nil declines, wherever the receiver is not a class this engine can
    # name: an Unknown receiver, and the generics that stand for a shape
    # rather than a class (`INTERNAL_GENERIC_NAMES`, which `base_nominal`
    # already refuses). A union is asked branch by branch.
    def self.class_of(receiver_type)
      case receiver_type
      when Nominal then class_object(receiver_type)
      when Generic
        if class_object?(receiver_type)
          # **Declines**, and the reason is that this cannot tell a class
          # from a module while Ruby's answer differs:
          #
          #   $ ruby -e '
          #   module M; end
          #   class C; end
          #   p [M.class, C.class, Comparable.class]
          #   '
          #   # => [Module, Class, Module]
          #   # ruby 3.4.10
          #
          # The first version of this branch answered `Class` for every
          # class object, which is right for `C` and wrong for `M` and
          # for every module a project writes. `Types` holds no index and
          # so cannot ask which it has, and section 0 ranks a wrong answer
          # below no answer -- so the branch that cannot tell says
          # nothing. Nothing regresses: before `024.85` this whole
          # question had no answer at all.
          #
          # The pasted session above is why. The one this replaced showed
          # only `class W; end; p W.class`, so the module case was never
          # checked against the interpreter and the branch read as
          # correct.
          nil
        else
          base = base_nominal(receiver_type)
          base && class_object(base)
        end
      when NilType then class_object(Nominal.new(name: "NilClass"))
      end
    end

    MAX_UNION_MEMBERS = 12
    MAX_NESTING = 3
    MAX_WEIGHT = 60

    # A normalized set of >= 2 distinct member types. Never nests another
    # Union — use Types.normalize_union to build one safely.
    Union = Data.define(:members) do
      def to_s
        members.map(&:to_s).join(" | ")
      end
    end

    # A placeholder used only *inside* a Semantic::GenericRule template
    # (Task 011) — e.g. `T` standing for a container's element type, `U`
    # for a block's return type. Never appears in a final, resolved type;
    # Semantic::GenericRuleRegistry substitutes every TypeParameter away
    # before returning a result.
    TypeParameter = Data.define(:name) do
      def to_s
        name
      end
    end

    # What a method's own block answers, inside that method's summary:
    # each caller's block takes its place.
    BLOCK_RESULT = TypeParameter.new(name: "block")

    # A block/proc's shape: `parameters` is the ordered list of types its
    # own parameters are bound to, `return_type` is what its body
    # evaluates to. Used both as a GenericRule template (with
    # TypeParameter placeholders) and as the concrete, evaluated shape a
    # caller reports back after actually running a block's body through
    # the same type evaluator (Task 011).
    ProcType = Data.define(:parameters, :return_type) do
      def to_s
        "(#{parameters.map(&:to_s).join(', ')}) -> #{return_type}"
      end
    end

    module_function

    # The class a value's type is an instance of, or nil when the type does
    # not name one. A `Generic` over a real class reads as that class:
    # `Hash[Unknown]` is a Hash, and a method the workspace adds to `Hash`
    # applies to it.
    #
    # Lives here because three separate consumers needed it and each was
    # taught separately, a release apart: MethodResolver in 0.1.8, then
    # LocalInferencer's instance-level and observed-evidence paths, then
    # the diagnostics engine -- each time as a fresh bug, because there was
    # no single place saying what a Generic receiver means.
    def base_nominal(type)
      case type
      when Nominal then type
      when Generic
        Nominal.new(name: type.name, rooted: type.rooted) unless INTERNAL_GENERIC_NAMES.include?(type.name)
      when ProcType then core("Proc")
      end
    end

    # A core or stdlib class, named absolutely.
    def core(name) = Nominal.new(name: name, rooted: true)

    # The type without what one literal of it happened to hold.
    def generalized(type)
      type.is_a?(Generic) && type.elements ? type.with(elements: nil) : type
    end

    def array_of(element, elements: nil)
      Generic.new(name: "Array", type_arg: element, elements: elements, rooted: true)
    end

    def hash_of(key, value, elements: nil)
      Generic.new(name: "Hash", type_args: [key, value], elements: elements, rooted: true)
    end

    # The union of what several paths produce, ignoring the paths that
    # produce nothing. NEVER when none of them does.
    def join(types)
      live = types.reject { |type| type.is_a?(Never) }
      live.empty? ? NEVER : normalize_union(live)
    end

    # Whether any part of the type is undetermined. A check that asserts
    # something about the user's code asks this first: `String | Unknown`
    # is a useful thing to complete on and not something to report about.
    def uncertain?(type)
      case type
      when Unknown, Never, TypeParameter then true
      when Union then type.members.any? { |member| uncertain?(member) }
      else false
      end
    end

    # The type as a person reads it. "or something unknown" is a fact the
    # engine needs and a reader does not.
    def display(type)
      case type
      when Union
        known = type.members.reject { |member| member.is_a?(Unknown) }
        known.empty? ? type.to_s : known.map { |member| display(member) }.uniq.join(" | ")
      when Generic
        return type.name if type.type_args.all?(Unknown)

        "#{type.name}[#{type.type_args.map { |argument| display(argument) }.join(", ")}]"
      when ProcType then "(#{type.parameters.map { |parameter| display(parameter) }.join(", ")}) -> #{display(type.return_type)}"
      else type.to_s
      end
    end

    # Flattens nested unions, removes duplicate members (structural
    # equality — Nominal/Union are Data classes), and unwraps to a bare
    # type when only one distinct member remains. Member order is
    # normalized so equivalent unions compare equal regardless of the
    # order branches were visited in.
    def normalize_union(types)
      flattened = types.flat_map { |t| t.is_a?(Union) ? t.members : [t] }
      # `Hash` and `Hash[Unknown]` say the same thing, so a union holding
      # both presents a single type as two alternatives. Reachable from any
      # union of a bare container literal with a call returning the same
      # container generically, e.g.
      # `reduce({}) { |acc, x| acc.merge(x => x) }`.
      #
      # The *generic* form survives, for two reasons. It is what the rest
      # of the engine already produces for a container whose element type
      # is unknown -- `[]` infers `Array[Unknown]` -- so keeping the plain
      # one made the same value render two different ways depending on the
      # path it arrived by (024.2). And only the generic form carries a
      # type argument for GenericRuleRegistry to dispatch on, so collapsing
      # to the plain one threw away the ability to resolve anything called
      # on the result.
      flattened = flattened.reject { |t| t.is_a?(Never) }
      settled = flattened.reject { |t| t.equal?(PENDING) }
      return PENDING if settled.empty? && !flattened.empty?

      flattened = settled
      generics = flattened.grep(Generic)
      informative = generics.reject { |t| t.type_args.all?(Unknown) }.map(&:name)
      unknown_generic = generics.map(&:name) - informative
      flattened = flattened.reject do |t|
        case t
        when Nominal then unknown_generic.include?(t.name)
        # `[]` beside `[1]` is an Array of Integer that happens to be empty.
        when Generic then t.type_args.all?(Unknown) && informative.include?(t.name)
        end
      end
      unique = flattened.group_by(&:itself).map { |type, same| merge_same(type, same) }.sort_by(&:to_s)

      case unique.size
      when 0 then UNKNOWN
      when 1 then unique.first
      # A list of forty classes tells a reader nothing, and is data rather
      # than a type.
      when (MAX_UNION_MEMBERS + 1).. then UNKNOWN
      else Union.new(members: unique.freeze)
      end
    end

    # Equal types may still differ in what a literal said about its
    # elements; two literals that disagree say nothing about either.
    def merge_same(type, same)
      return type unless type.is_a?(Generic) && same.length > 1
      return type if same.all? { |other| other.elements == type.elements }

      type.with(elements: nil)
    end

    # Removes a `nil` member from a (possibly union) type, e.g. after a
    # truthiness guard. A type that was exactly `nil` widens to Unknown,
    # since asserting truthiness of something statically known to be nil
    # only would indicate dead code, not a real narrower type.
    def remove_nil(type)
      case type
      when NilType then UNKNOWN
      when Union then normalize_union(type.members.reject { |m| m == NIL })
      else type
      end
    end

    # Replaces every TypeParameter in `type` with its binding from
    # `bindings` (a name-String => Types value Hash), recursing through
    # Generic/Union/ProcType — shared by Semantic::GenericRuleRegistry
    # (Task 011's built-in container rules) and Signatures::Environment
    # (Task 012's RBS/RBI-sourced signatures), since both resolve a
    # template return type against a receiver's actual bound type
    # argument the same way. An unbound TypeParameter (no entry in
    # `bindings`) widens to Unknown rather than leaking a placeholder
    # name into a final, caller-visible type.
    def substitute(type, bindings)
      case type
      when TypeParameter then bindings.fetch(type.name, UNKNOWN)
      when Generic
        type.with(type_args: type.type_args.map { |arg| substitute(arg, bindings) },
                  elements: substitute_elements(type.elements, bindings))
      when Union then normalize_union(type.members.map { |member| substitute(member, bindings) })
      when ProcType
        ProcType.new(parameters: type.parameters.map { |p| substitute(p, bindings) },
                      return_type: substitute(type.return_type, bindings))
      else type
      end
    end

    def substitute_elements(elements, bindings)
      case elements
      when Array then elements.map { |type| substitute(type, bindings) }
      when Hash then elements.transform_values { |type| substitute(type, bindings) }
      end
    end

    # `type` with nothing in it still being found out.
    def concluded(type)
      case type
      when PENDING then UNKNOWN
      when Generic
        elements = type.elements
        elements = elements.map { |element| concluded(element) } if elements.is_a?(Array)
        elements = elements.transform_values { |element| concluded(element) } if elements.is_a?(Hash)
        type.with(type_args: type.type_args.map { |arg| concluded(arg) }, elements: elements)
      when Union then normalize_union(type.members.map { |member| concluded(member) })
      when ProcType
        ProcType.new(parameters: type.parameters.map { |p| concluded(p) }, return_type: concluded(type.return_type))
      else type
      end
    end

    # `type` with nothing said below `depth` containers in: a method that
    # wraps what it answered last time answers something new every time.
    # Inside a container, a list of one thing or a list of another is a
    # list of either: each kept apart doubles what the next one holds.
    # A list or a hash of lists or hashes doubles with every level, so what
    # is still too much to read at that depth is cut at a lesser one.
    def bounded(type)
      nesting(type) <= MAX_NESTING ? readable(type) : lessened(type)
    end

    # `type`, unless there is more of it than anybody could read.
    def readable(type) = weight(type) <= MAX_WEIGHT ? type : lessened(type)

    def lessened(type)
      MAX_NESTING.downto(0).lazy.map { |depth| cut(type, depth) }.find { |cut| weight(cut) <= MAX_WEIGHT } || UNKNOWN
    end

    # How many types are written in `type`, counted no further than needed.
    def weight(type, limit = MAX_WEIGHT)
      parts(type).reduce(1) do |sum, part|
        break sum if sum > limit

        sum + weight(part, limit - sum)
      end
    end

    def nesting(type)
      within = parts(type).map { |part| nesting(part) }.max || 0
      type.is_a?(Generic) && !class_object?(type) ? within + 1 : within
    end

    def parts(type)
      case type
      when Generic then type.type_args
      when Union then type.members
      when ProcType then [*type.parameters, type.return_type]
      else []
      end
    end

    def cut(type, depth)
      case type
      when Generic
        return type if class_object?(type)
        return type.with(type_args: [UNKNOWN], elements: nil) if depth.zero?

        type.with(type_args: type.type_args.map { |arg| cut(arg, depth - 1) }, elements: nil)
      when Union
        members = depth < MAX_NESTING ? one_of_each(type.members) : type.members
        normalize_union(members.map { |member| cut(member, depth) })
      else type
      end
    end

    def one_of_each(members)
      containers, others = members.partition { |member| member.is_a?(Generic) && !class_object?(member) }
      others + containers.group_by { |one| [one.name, one.rooted, one.type_args.length] }.map do |_, same|
        next same.first if same.one?

        same.first.with(type_args: same.map(&:type_args).transpose.map { |args| normalize_union(args) }, elements: nil)
      end
    end

    # Equal in everything that is known of them, a literal's value and its
    # elements included, which `==` leaves out.
    def identical?(one, other)
      return true if one.equal?(other)
      return false unless one.class == other.class

      case one
      when Nominal then one.name == other.name && one.rooted == other.rooted && one.literal == other.literal
      when Generic
        one.name == other.name && one.rooted == other.rooted && all_identical?(one.type_args, other.type_args) &&
          all_identical?(one.elements, other.elements)
      when Union then all_identical?(one.members, other.members)
      when ProcType
        all_identical?(one.parameters, other.parameters) && identical?(one.return_type, other.return_type)
      else one == other
      end
    end

    # The same for a list of types, for named ones, and for none.
    def all_identical?(some, others)
      return some == others unless some.is_a?(Enumerable) && some.class == others.class && some.size == others.size
      return some.all? { |name, type| others.key?(name) && identical?(type, others[name]) } if some.is_a?(Hash)

      some.zip(others).all? { |one, other| identical?(one, other) }
    end
  end
end
