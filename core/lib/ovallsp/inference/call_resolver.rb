# frozen_string_literal: true

require_relative "../types"
require_relative "../index/symbol_id"
require_relative "../signatures/overload_resolver"
require_relative "call"
require_relative "container_methods"
require_relative "../library/known_returns"
require_relative "compatibility"

module Ovallsp
  module Inference
    # What a method call evaluates to, given its receiver's type and an
    # already-evaluated Call. UNKNOWN when nothing here can say.
    class CallResolver
      RELATION_LIKE = %w[Array Relation CollectionProxy].freeze
      RELATIONS = %w[Relation CollectionProxy].freeze

      # `[first, 1]`: `relation.first` is one record and may be nil,
      # `relation.first(3)` is a list and is left to the rules for lists.
      RECORD_FINDERS = {
        first: [:optional, 0], last: [:optional, 0], take: [:optional, 0],
        first!: [:certain, 0], last!: [:certain, 0], take!: [:certain, 0], sole: [:certain, 0],
        find: [:certain, 1], find_by: [:optional, nil], find_by!: [:certain, nil]
      }.freeze
      # What asking a query a question answers, whichever model it is of.
      RELATION_ANSWERS = {
        exists?: "Boolean", any?: "Boolean", none?: "Boolean", many?: "Boolean", one?: "Boolean", empty?: "Boolean",
        count: "Integer", size: "Integer", length: "Integer", update_all: "Integer", delete_all: "Integer",
        to_sql: "String"
      }.freeze
      RELATION_BUILDERS = %i[
        all rewhere reselect or merge and invert_where in_order_of with_recursive with extending lock from
        left_joins left_outer_joins strict_loading create_with annotate optimizer_hints regroup excluding without unscoped
        only except reverse_order not missing associated
      ].freeze
      RECORD_BUILDERS = %i[
        new build create create! find_or_create_by find_or_create_by! find_or_initialize_by create_or_find_by
        create_or_find_by! first_or_create first_or_create! first_or_initialize find_sole_by
      ].freeze
      LISTS = %i[pluck ids destroy_all].freeze

      # What Ruby's own conventions promise on any receiver at all. Each of
      # these is defined on Object or is a conversion whose name states its
      # answer; nothing else can be said about an unknown receiver.
      ANY_RECEIVER = {
        nil?: "Boolean", is_a?: "Boolean", kind_of?: "Boolean", instance_of?: "Boolean", respond_to?: "Boolean",
        equal?: "Boolean", eql?: "Boolean", frozen?: "Boolean", :! => "Boolean",
        to_s: "String", inspect: "String", to_str: "String", to_sym: "Symbol", to_i: "Integer", to_f: "Float",
        object_id: "Integer"
      }.freeze
      ANY_RECEIVER_SELF = %i[freeze dup clone itself tap].freeze

      # Overloads whose first match is the everyday one: `list[i]` with an
      # unknown `i` is an element far more often than a slice, and
      # `1 + unknown` an Integer more often than a Complex.
      FIRST_OVERLOAD_WINS = %i[[] + - * / % **].freeze
      MAX_AMBIGUOUS_RETURNS = 2

      def initialize(services:, trail:, classes: Classes.new(services))
        @services = services
        @trail = trail
        @classes = classes
        @compatibility = Compatibility.new(classes: classes, signatures: services.signatures)
        @containers = ContainerMethods.new(self)
      end

      attr_reader :compatibility

      def resolve(receiver, call)
        result =
          case receiver
          when Types::Union then on_union(receiver, call)
          when Types::Unknown, Types::TypeParameter, Types::Never, nil then on_unknown(receiver, call)
          when Types::ProcType then on_proc(receiver, call)
          else on_known(receiver, call)
          end
        call.block.call([]) if call.block && !call.block.called?
        result || Types::UNKNOWN
      end

      # `super` from `owner`'s own `name`: the same call, answered by what
      # comes after `owner` in its ancestry.
      def resolve_super(self_type, owner, call)
        lookup, singleton = Types.class_object_lookup(self_type)
        nominal = Types.base_nominal(lookup)
        return Types::UNKNOWN unless nominal

        chain = lookup_owners(nominal, singleton)
        position = chain.index { |name, _| bare(name) == bare(owner) }
        chain = chain.drop(position + 1) if position
        chain.each do |name, on_singleton|
          source = source_candidates(name, call.name, on_singleton).find { |c| bare(c.owner) == bare(name) }
          type = source && source_type(source.symbol_id, call, self_type)
          return type if type

          signature = signature_at(name, call.name, on_singleton)
          return apply_signature(signature, self_type, call) if signature
        end
        Types::UNKNOWN
      end

      # The type of `element`s a `for` or a splat walks over.
      def element_type(collection)
        seen = nil
        resolve(collection, Call.simple(:each, block: CallableBlock.new do |types|
          seen = types.first
          Types::UNKNOWN
        end))
        seen || Types::UNKNOWN
      end

      # --- one kind of receiver each -----------------------------------

      # Unknown members first, so that a literal block is last evaluated
      # with the parameters somebody could name.
      def on_union(union, call)
        return Types.join(union.members.map { |member| resolve(member, call) }) if asks_class?(call)

        members = union.members.reject { |member| member == Types::NIL }
                       .sort_by { |member| member.is_a?(Types::Unknown) ? 0 : 1 }
        call = call.dup.tap { |shared| shared.block = SharedBlock.new(call.block) } if call.block && members.length > 1
        results = members.map { |member| resolve(member, call) }
        Types.join(admitting_unknown(results))
      end

      # What one member answers with `Array[String]` and another with an
      # Array of nobody knows what is not an Array of String. An array known
      # to be empty takes nothing from the other.
      def admitting_unknown(results)
        types = results.flat_map { |type| type.is_a?(Types::Union) ? type.members : [type] }
        doubtful = types.grep(Types::Generic).select { |type| type.elements != [] && type.type_args.all?(Types::Unknown) }.map(&:name)
        types.map do |type|
          next type unless type.is_a?(Types::Generic) && doubtful.include?(type.name)

          type.with(type_args: type.type_args.map { |argument| Types.join([argument, Types::UNKNOWN]) }, elements: nil)
        end
      end

      def on_unknown(receiver, call)
        if ANY_RECEIVER_SELF.include?(call.name)
          call.block&.call([Types::UNKNOWN])
          return receiver || Types::UNKNOWN
        end
        return call.block.call([Types::UNKNOWN]) if call.name == :then && call.block

        name = ANY_RECEIVER[call.name] if call.positionals.length <= 1
        return Types.core(name) if name

        receiver.equal?(Types::PENDING) ? receiver : Types::UNKNOWN
      end

      def on_proc(receiver, call)
        return receiver.return_type if %i[call () [] yield ===].include?(call.name)

        on_known(Types.core("Proc"), call)
      end

      def on_known(receiver, call)
        return class_of(receiver) if asks_class?(call)

        receiver = Types.core("NilClass") if receiver == Types::NIL
        # The same object, with whatever the module adds.
        return Types.join([receiver, Types::UNKNOWN]) if call.name == :extend && !call.bare? && !Types.class_object?(receiver)

        dispatched = dispatched_name(call)
        return resolve(receiver, dispatched) if dispatched

        special = @containers.resolve(receiver, call) unless redefined?(receiver, call.name)
        return special if special

        Types.class_object?(receiver) ? on_class_object(receiver, call) : on_instance(receiver, call)
      end

      def asks_class?(call) = call.name == :class && call.bare? && !call.block

      # `Widget.class` is Class, and a module's is Module; only a name whose
      # ancestry is known says which.
      def class_of(receiver)
        unless Types.class_object?(receiver)
          return module?(receiver) ? Types::UNKNOWN : Types.class_of(receiver) || Types::UNKNOWN
        end

        described = Types.base_nominal(receiver.type_arg)
        described && @classes.descends?(described.name, "BasicObject") ? Types.core("Class") : Types::UNKNOWN
      end

      # The workspace reopened this container and replaced the method.
      def redefined?(receiver, name)
        nominal = Types.base_nominal(receiver)
        return false unless nominal

        source_candidates(nominal.lookup_name, name, false).any? do |candidate|
          bare(candidate.owner) == nominal.name && !candidate.declarations.empty?
        end
      end

      # `x.public_send(:name, ...)` is `x.name(...)`.
      def dispatched_name(call)
        return nil unless %i[send public_send __send__].include?(call.name)

        name = call.literal_arguments.first
        return nil unless name.is_a?(Symbol)

        Call.new(name: name, positionals: call.positionals.drop(1), keywords: call.keywords, splat: call.splat,
                 keyword_splat: call.keyword_splat, block: call.block,
                 literal_arguments: call.literal_arguments.drop(1))
      end

      def on_instance(receiver, call)
        return on_boolean(receiver, call) if receiver.name == "Boolean"

        generic = relation_rule(receiver, call) || scoped_on_relation(receiver, call)
        return generic if generic

        nominal = Types.base_nominal(receiver)
        own = nominal && signature_at(nominal.lookup_name, call.name, false)
        return apply_signature(own, receiver, call) if own&.direct && informative?(own)

        from_model = model_member(receiver, call)
        return from_model if from_model

        found = nominal && source_method(nominal, call, singleton: false, self_type: receiver)
        return found if found

        inherited = own || (nominal && inherited_signature(nominal, call.name, singleton: false))
        return Types::UNKNOWN if inherited && replaced?(nominal, inherited)

        answer = apply_signature(inherited, receiver, call) if inherited
        return answer if answer && !answer.is_a?(Types::Unknown)

        observed(receiver, call.name) || relation_as_list(receiver, call) || answer || aliased(nominal, receiver, call)
      end

      # `alias send_action send`: another name for something Ruby defines.
      # Followed to its end at once, so what it is called there is not
      # followed again.
      def aliased(nominal, receiver, call)
        return nil if nominal.nil? || call.original

        target = @services.method_resolver&.alias_target(nominal, call.name, singleton: Types.class_object?(receiver))
        return nil if target.nil? || target.overridden

        resolve(receiver, call.dup.tap { |renamed| renamed.name = target.name.to_sym; renamed.original = true })
      end

      def on_boolean(receiver, call)
        signature = signature_at("::TrueClass", call.name, false)
        signature && apply_signature(signature, receiver, call)
      end

      def on_class_object(receiver, call)
        nominal = Types.base_nominal(receiver.type_arg)
        return Types::UNKNOWN unless nominal
        # Of a constant nothing declares, only what `new` makes is known.
        return Types::UNKNOWN unless call.name == :new || @classes.heard_of?(nominal.name)

        own = signature_at(nominal.lookup_name, call.name, true)
        if own&.direct
          answer = apply_signature(own, receiver, call)
          return answer unless answer.is_a?(Types::Unknown)
        end
        return Types::UNKNOWN if anonymous_class_factory?(nominal, call.name)
        return instantiate(nominal, receiver, own, call) if call.name == :new

        finder = class_level_finder(nominal.name, call)
        return finder if finder

        found = source_method(nominal, call, singleton: true, self_type: receiver)
        return found if found

        inherited = own || inherited_signature(nominal, call.name, singleton: true) ||
                    signature_at("::Class", call.name, false)
        return Types::UNKNOWN if inherited && replaced?(nominal, inherited, singleton: true)

        answer = inherited && apply_signature(inherited, receiver, call)
        return answer if answer && !answer.is_a?(Types::Unknown)

        observed(receiver, call.name) || answer || aliased(nominal, receiver, call)
      end

      ANONYMOUS_CLASS_FACTORIES = { "Struct" => %i[new], "Class" => %i[new], "Module" => %i[new], "Data" => %i[define] }.freeze

      # `Struct.new(:a)` answers a class this engine has no name for yet;
      # the constant it is assigned to is what names it.
      def anonymous_class_factory?(nominal, name)
        ANONYMOUS_CLASS_FACTORIES.fetch(bare(nominal.name), []).include?(name)
      end

      def instantiate(nominal, receiver, signature, call)
        own = source_method(nominal, call, singleton: true, self_type: receiver)
        return own if own

        inherited = signature && apply_signature(signature, receiver, call)
        return inherited if inherited.is_a?(Types::Generic)

        # An `initialize` that takes a block hands it whatever it yields.
        source_method(nominal, call_initialize(call), singleton: false, self_type: nominal) if call.block
        nominal
      end

      def call_initialize(call)
        Call.new(name: :initialize, positionals: call.positionals, keywords: call.keywords, splat: call.splat,
                 keyword_splat: call.keyword_splat, block: call.block)
      end

      # --- source methods ----------------------------------------------

      def source_method(nominal, call, singleton:, self_type:)
        return nil unless @services.method_resolver && @services.method_analyzer

        candidate = @services.method_resolver
                             .resolve(receiver_type: nominal, name: call.name, context: { singleton: singleton })
                             .min_by(&:lookup_rank)
        candidate && source_type(candidate.symbol_id, call, self_type)
      end

      def source_candidates(owner, name, singleton)
        return [] unless @services.method_resolver

        @services.method_resolver.resolve(receiver_type: Types::Nominal.new(name: owner), name: name,
                                          context: { singleton: singleton })
      end

      def source_type(symbol_id, call, self_type)
        known = Library::KnownReturns.type(symbol_id)
        if known
          call.block&.call([])
          return resolved(known, self_bindings(self_type))
        end

        analyzer = @services.method_analyzer
        return nil unless analyzer

        summary = analyzer.summarize(symbol_id: symbol_id, trail: @trail)
        @trail.depend_on(summary)
        block_type = call.block ? call.block.call(summary.yields) : Types::UNKNOWN
        type = as_received(summary.return_type_with(block_type, self_bindings(self_type)), symbol_id.owner, self_type)
        if Types.uncertain?(type)
          inferred = analyzer.infer_call(symbol_id: symbol_id, call: call, self_type: self_type, trail: @trail,
                                         block_type: block_type)
          type = inferred unless inferred.nil? || (inferred.is_a?(Types::Unknown) && type.is_a?(Types::Unknown))
        end
        return type if type.equal?(Types::PENDING)

        type unless type.is_a?(Types::Unknown) || (type == Types::NIL && placeholder?(symbol_id))
      end

      # `def options; end`: there to be overridden, not to answer nil.
      def placeholder?(symbol_id)
        index = @services.workspace_index
        declarations = index&.declarations_with_uri(symbol_id).to_a
        declarations.any? && declarations.all? { |uri, declaration| ["", "nil"].include?(index.body_source(uri, declaration).to_s.strip) }
      end

      # A method is read as its owner's; called on a descendant, `self` and
      # `new` in it are the descendant's.
      def as_received(type, owner, self_type)
        owner = bare(owner.to_s)
        lookup, = Types.class_object_lookup(self_type)
        return type unless lookup.is_a?(Types::Nominal) && bare(lookup.name) != owner

        case type
        when Types::Nominal then bare(type.name) == owner ? lookup : type
        when Types::Union then Types.normalize_union(type.members.map { |member| as_received(member, owner, self_type) })
        when Types::Generic
          return type unless Types.class_object?(type) || type.type_args.any?

          type.with(type_args: type.type_args.map { |argument| as_received(argument, owner, self_type) })
        else type
        end
      end

      def module?(type)
        nominal = Types.base_nominal(type)
        nominal && @services.hierarchy_index&.module?(nominal.name)
      end

      # A class with a `then` of its own does not answer as `Object` does,
      # whether or not what it does answer could be told. Nor does a module
      # whose includers have one.
      def replaced?(nominal, signature, singleton: false)
        name = signature.symbol_id.name
        return false if signature.direct && !%w[Object Kernel BasicObject].include?(bare(signature.symbol_id.owner))
        return true if source_candidates(nominal.name, name, singleton).any?

        !singleton && module?(nominal) && @services.workspace_index&.method_owners(name.to_s, kind: :instance_method).to_a.any? do |owner|
          @services.hierarchy_index.alongside?(nominal.name, owner)
        end
      end

      # --- signatures --------------------------------------------------

      def signature_at(owner, name, singleton)
        return nil unless @services.signatures

        @services.signatures.method_signatures(
          Index::SymbolId.new(kind: singleton ? :singleton_method : :instance_method,
                              owner: Index::SymbolId.qualify_owner(owner), name: name.to_s, discriminator: nil)
        )
      rescue StandardError
        nil
      end

      def informative?(signature)
        signature.overloads.any? { |overload| !overload.return_type.is_a?(Types::Unknown) }
      end

      def inherited_signature(nominal, name, singleton:)
        lookup_owners(nominal, singleton).each do |owner, on_singleton|
          signature = signature_at(owner, name, on_singleton)
          return signature if signature
        end
        nil
      end

      def lookup_owners(nominal, singleton)
        owners = @services.method_resolver&.lookup_owners(nominal, singleton: singleton)
        owners.nil? || owners.empty? ? [[nominal.lookup_name, singleton]] : owners
      end

      def apply_signature(signature, receiver, call)
        known = Library::KnownReturns.type(signature.symbol_id)
        if known
          call.block&.call([])
          return resolved(known, self_bindings(receiver))
        end

        bindings = receiver_bindings(signature, receiver)
        overloads = select_overloads(signature, call, bindings)
        answer = nil
        results = overloads.map do |overload|
          bound = bind_arguments(overload, call, bindings)
          if call.block && overload.block_type
            answer ||= call.block.call(overload.block_type.parameters.map { |type| opened(signature, resolved(type, bound)) })
            bound = @compatibility.unify(overload.block_type.return_type, answer, bound)
          end
          opened(signature, resolved(overload.return_type, bound))
        end
        combine(results.uniq, call)
      end

      # `open(path)` is a File, and the signature says only IO. What
      # `open("| command")` answers is an IO, and a File has all of those
      # methods.
      def opened(signature, type)
        return type unless signature.symbol_id.name == "open" && %w[Object Kernel].include?(bare(signature.symbol_id.owner))

        Types.join((type.is_a?(Types::Union) ? type.members : [type]).map { |member| member == Types.core("IO") ? Types.core("File") : member })
      end

      def self_bindings(receiver)
        lookup, singleton = Types.class_object_lookup(receiver)
        {
          "self" => receiver, "instance" => singleton ? lookup : receiver,
          # What a module's method runs on is of some class that includes it.
          "class" => singleton ? receiver : (Types.class_of(receiver) unless module?(lookup)) || Types::UNKNOWN
        }
      end

      def receiver_bindings(signature, receiver)
        _, singleton = Types.class_object_lookup(receiver)
        bindings = self_bindings(receiver)
        return bindings unless receiver.is_a?(Types::Generic) && !singleton

        parameters = @services.signatures.type_parameters(Index::SymbolId.qualify_owner(signature.symbol_id.owner))
        parameters.reverse.zip(receiver.type_args.reverse) { |name, type| bindings[name] = type if type }
        bindings
      end

      def select_overloads(signature, call, bindings)
        shaped = signature.overloads.select { |overload| shape_matches?(overload, call) }
        return signature.overloads if shaped.empty?

        if call.block
          with_block = shaped.select(&:block_type)
          shaped = with_block unless with_block.empty?
        end
        narrow_by_arguments(shaped, call, bindings)
      end

      # Keywords given to a method that declares none arrive as one last
      # hash: `defaults.merge(name: "x")`.
      def shape_matches?(overload, call)
        count = call.positional_count
        names = call.keyword_names
        if names&.any? && takes_no_keywords?(overload)
          count &&= count + 1
          names = []
        end
        Signatures::OverloadResolver.matches?(overload, count, names, !call.block.nil?)
      end

      def takes_no_keywords?(overload)
        overload.required_keywords.empty? && overload.optional_keywords.empty? && overload.rest_keyword.nil?
      end

      # Overloads are tried in order and the first that fits is the one
      # Ruby's documentation means; one that only *might* fit leaves the
      # later ones standing.
      def narrow_by_arguments(overloads, call, bindings)
        kept = []
        overloads.each do |overload|
          bound = bindings.reject { |name, _| overload.type_parameters.include?(name) }
          verdict = @compatibility.accepts?(overload, call, bound)
          next if verdict == :no

          kept << overload
          break if verdict == :yes
        end
        kept.empty? ? overloads : kept
      end

      def bind_arguments(overload, call, bindings)
        bound = bindings.reject { |name, _| overload.type_parameters.include?(name) }
        positionals = call.positionals
        if call.keywords.any? && takes_no_keywords?(overload)
          positionals += [Types.hash_of(Types.core("Symbol"), Types.normalize_union(call.keywords.values))]
        end
        @compatibility.pair(overload, positionals).each do |declared, actual|
          bound = @compatibility.unify(declared, actual, bound)
        end
        call.keywords.each do |name, actual|
          declared = overload.required_keywords[name] || overload.optional_keywords[name]
          bound = @compatibility.unify(declared, actual, bound) if declared
        end
        bound
      end

      def combine(results, call)
        return results.first if results.length <= 1
        return Types.join([results.first, Types::UNKNOWN]) if FIRST_OVERLOAD_WINS.include?(call.name)
        return Types::UNKNOWN if results.length > MAX_AMBIGUOUS_RETURNS && results.any?(Types::Unknown)

        Types.join(results)
      end

      def resolved(type, bindings)
        readable(Types.substitute(type, bindings))
      end

      # RBS's own vocabulary turned into types a program has: an alias
      # becomes what it stands for, an interface becomes unknown.
      def readable(type)
        case type
        when Types::Nominal
          return type if type.name.match?(/\A[A-Z]/) && !type.name.include?("::_")

          expanded = @services.signatures&.expand_alias(type.name)
          expanded ? readable(expanded) : Types::UNKNOWN
        when Types::Union then Types.normalize_union(type.members.map { |member| readable(member) })
        else type
        end
      end

      # --- Rails and observed types ------------------------------------

      def relation_rule(receiver, call)
        return nil unless receiver.is_a?(Types::Generic)
        return nil if !RELATIONS.include?(receiver.name) && (@services.signatures || redefined?(receiver, call.name))

        @services.generic_rules.resolve(
          receiver_type: receiver, method_name: call.name, arguments: call.positionals,
          block: call.block && ->(types) { call.block.call(types) }
        ) || (RELATION_LIKE.include?(receiver.name) ? relation_member(receiver, call) : nil)
      end

      # A relation answers every list question by loading itself.
      def relation_as_list(receiver, call)
        return nil unless RELATIONS.include?(receiver.name)

        list = Types.array_of(receiver.type_arg)
        answer = on_known(list, call)
        answer unless answer.is_a?(Types::Unknown)
      end

      def relation_member(receiver, call)
        if RELATIONS.include?(receiver.name)
          answer = query_answer(receiver, call)
          return answer if answer
        end

        certainty, arity = RECORD_FINDERS[call.name]
        return nil unless certainty && (arity.nil? || call.positional_count == arity) && !call.block

        certainty == :optional ? Types.normalize_union([receiver.type_arg, Types::NIL]) : receiver.type_arg
      end

      def query_answer(relation, call)
        name = call.name
        return Types.core(RELATION_ANSWERS[name]) if RELATION_ANSWERS.key?(name)
        return relation if RELATION_BUILDERS.include?(name) || name == :select && !call.block
        return relation.type_arg if RECORD_BUILDERS.include?(name)

        Types.array_of(name == :destroy_all ? relation.type_arg : Types::UNKNOWN) if LISTS.include?(name)
      end

      # A scope or class method, called on a query of the class.
      def scoped_on_relation(receiver, call)
        return nil unless RELATIONS.include?(receiver.name)

        model = Types.base_nominal(receiver.type_arg)
        model && source_method(model, call, singleton: true, self_type: Types.class_object(model))
      end

      def class_level_finder(class_name, call)
        return nil unless record_class?(class_name)

        model = Types::Nominal.new(name: bare(class_name))
        relation = Types::Generic.new(name: "Relation", type_arg: model)
        case call.name
        when :find then call.positional_count == 1 ? model : nil
        when :find_by then Types.normalize_union([model, Types::NIL])
        when :where, :all then relation
        else relation_member(relation, call) || relation_rule(relation, call)
        end
      end

      RECORD_ROOTS = %w[ApplicationRecord ActiveRecord::Base].freeze

      # A model is one the running application reported, or a class whose
      # source says it descends from one of ActiveRecord's.
      def record_class?(name)
        return true if @services.model_registry.known_model?(name)

        RECORD_ROOTS.any? { |root| bare(name) != root && @classes.descends?(name, root) }
      end

      def model_member(receiver, call)
        return nil unless receiver.is_a?(Types::Nominal)

        registry = @services.model_registry
        return nil unless registry.known_model?(receiver.name)

        if (association = registry.association(receiver.name, call.name))
          association_type(association)
        elsif (column = registry.column(receiver.name, call.name))
          return Types::UNKNOWN if column.ruby_type == "Untyped"

          base = Types::Nominal.new(name: column.ruby_type)
          column.nullable ? Types.normalize_union([base, Types::NIL]) : base
        end
      end

      def association_type(association)
        target = Types::Nominal.new(name: association.class_name)
        case association.macro
        when :belongs_to then association.optional ? Types.normalize_union([target, Types::NIL]) : target
        when :has_one then Types.normalize_union([target, Types::NIL])
        when :has_many, :has_and_belongs_to_many then Types::Generic.new(name: "CollectionProxy", type_arg: target)
        end
      end

      def observed(receiver, name)
        store = @services.observation_store
        return nil unless store

        lookup, singleton = Types.class_object_lookup(receiver)
        nominal = Types.base_nominal(lookup)
        return nil unless nominal

        own = Index::SymbolId.new(kind: singleton ? :singleton_method : :instance_method,
                                  owner: Index::SymbolId.qualify_owner(nominal.name), name: name.to_s,
                                  discriminator: nil)
        candidates = source_candidates(nominal.name, name, singleton).sort_by(&:lookup_rank).map(&:symbol_id)
        evidence = [own, *candidates].uniq.filter_map { |symbol_id| store.evidence_for(symbol_id) }.first
        type = evidence&.return_type
        type unless type.is_a?(Types::Unknown)
      end

      def bare(name) = Index::SymbolId.bare_name(name)
    end
  end
end
