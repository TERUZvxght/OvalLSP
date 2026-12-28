# frozen_string_literal: true

require "prism"
require_relative "finding"
require_relative "../interpreter"
require_relative "../types"
require_relative "../index/symbol_id"
require_relative "../index/type_name_resolution"
require_relative "../index/source_location"
require_relative "../inference/classes"
require_relative "../inference/compatibility"
require_relative "../library/known_returns"
require_relative "../signatures/environment"

module Ovallsp
  module Diagnostics
    # Every call the analysis of a document evaluated, asked three things:
    # is there such a method, does it take what it is given, and may it be
    # called from here. The types are the ones hover and completion show;
    # nothing is reported that rests on a type with an unknown part, on a
    # class whose methods cannot all be listed, or on a method whose
    # parameters are not known.
    class CallChecker
      # `declaration` is a source method's parameters, `signature` an RBS
      # one's overloads.
      Method = Data.define(:declaration, :signature, :owner, :visibility, :sole)
      Site = Data.define(:node, :receiver, :call, :rescued, :self_known)

      # What a method answers `NoMethodError` for is not decided by its
      # receiver's class.
      ALWAYS_THERE = %w[
        respond_to? method send __send__ public_send instance_variable_get instance_variable_set
      ].freeze
      # Nil answers these, or is asked them on purpose.
      # What JRuby gives Ruby's own classes, called only where it runs.
      ON_JRUBY = %w[to_java java_class from_java_bytes to_java_bytes].freeze
      SETTERS_AND_INDEX = %w[[] []=].freeze
      # Any object may answer these to a coercion the signature does not
      # name: `1 + money`, `list == relation`.
      COERCING = %w[== != === =~ !~ <=> eql? equal?].freeze
      # Ruby takes more than the signatures it ships with say.
      TAKES_MORE_THAN_DECLARED = [
        %w[Time local], %w[Time mktime], %w[Time gm], %w[Time utc], %w[Thread each_caller_location],
        %w[DateTime new_offset], %w[Socket accept_loop], %w[Socket tcp], %w[Socket tcp_server_sockets],
        %w[DateTime civil], %w[DateTime new], %w[DateTime initialize], %w[DateTime jd], %w[Date jd], %w[Date civil],
        %w[Pathname initialize], %w[Pathname expand_path], %w[Pathname write], %w[Pathname binwrite], %w[Gem::Requirement create],
        %w[Gem::Requirement new], %w[Gem::Requirement initialize], %w[File join], %w[Gem bin_path],
        %w[RBS::Unnamed::ENVClass replace], %w[RBS::Unnamed::ENVClass update], %w[RBS::Unnamed::ENVClass merge!]
      ].freeze
      ARITHMETIC = %w[+ - * / % ** & | ^ < > <= >= <=> divmod fdiv].freeze

      def initialize(document:, analysis:, context:, macros: [], guarded: ->(_name, _line) { false }, strict: false)
        @document = document
        @analysis = analysis
        @context = context
        @strict = strict
        @macros = macros.to_set
        @guarded = guarded
        @lines = document.text.split("\n", -1)
        services = context.local_inferencer.services
        @classes = Inference::Classes.new(services)
        @compatibility = Inference::Compatibility.new(classes: @classes, signatures: context.signatures,
                                                       tolerant: true)
        @methods = {}
      end

      def findings
        collector = SiteCollector.new(@analysis)
        @analysis.root.accept(collector)
        @tested_names = collector.tested_names
        @asked_names = collector.asked_names
        @refined = collector.refined
        @tested_values = collector.tested_values
        collector.sites.flat_map { |site| check(site) } + undefined_names(collector.bare_names)
      end

      private

      def check(site)
        node = site.node
        name = node.name.to_s
        range = range_of(node)
        return [] if @macros.include?(range) || site.rescued || @tested_names.include?(name) || ALWAYS_THERE.include?(name)
        return [] if ON_JRUBY.include?(name)

        on_self = node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode)
        return [] if !on_self && @asked_names.include?(name)
        return [] if on_self && (!self_known?(site, name) || @guarded.call(name, range[:start][:line]))
        return [] if @tested_values.include?(node.receiver&.slice)

        receiver = node.safe_navigation? ? Types.remove_nil(site.receiver) : site.receiver
        return [] if receiver.nil?
        # What else it may be does not change that it may be nil.
        return possibly_nil?(receiver) ? on_nil(node, name) : [] if Types.uncertain?(receiver)

        branches = receiver.is_a?(Types::Union) ? receiver.members : [receiver]
        nil_branches, others = branches.partition { |branch| branch == Types::NIL }
        others = nil_branches if others.empty?
        verdicts = others.map { |branch| method_of(branch, name) }
        return [] if verdicts.include?(:unknown)
        # `using` may add a method to anything here.
        return @refined ? [] : missing(node, others, name) if verdicts.all?(:absent)
        return [] if verdicts.include?(:absent)

        shape = verdicts.length == 1 ? misuse(site, verdicts.first) : []
        shape.empty? && possibly_nil?(receiver) ? on_nil(node, name) : shape
      end

      # A lambda is often run as something else -- a callback, a scope --
      # so in one only a name that nothing at all defines is wrong.
      def self_known?(site, name)
        return site.self_known unless site.self_known == :lambda

        !Types.class_object?(site.receiver) && %i[instance_method singleton_method].all? do |kind|
          @context.workspace_index.method_owners(name, kind: kind).empty?
        end
      end

      def possibly_nil?(receiver)
        @strict && receiver.is_a?(Types::Union) && receiver.members.include?(Types::NIL)
      end

      def missing(node, branches, name)
        described = Types.display(Types.normalize_union(branches.map { |branch| plain(branch) }))
        described = branches.first.type_arg.to_s if branches.length == 1 && Types.class_object?(branches.first)
        described = "nil" if branches == [Types::NIL]
        [finding("unknown-method", "#{described} has no method named `#{name}`", range_of(node),
                 evidence: { receiver: described, ancestors_closed: true })]
      end

      def on_nil(node, name)
        return [] unless method_of(Types::NIL, name) == :absent

        [finding("possible-nil", "`#{name}` is called on something that may be nil", range_of(node))]
      end

      # A generic by its class name alone: a report names what lacks the
      # method, and `Array[Integer]` does not lack it any more than `Array`.
      def plain(type)
        type.is_a?(Types::Generic) && !Types.class_object?(type) ? Types::Nominal.new(name: type.name) : type
      end

      # --- whether there is such a method ------------------------------

      # A Method, `:absent`, or `:unknown`.
      def method_of(type, name)
        key = [type, name]
        @methods.fetch(key) { @methods[key] = look_up(type, name) }
      end

      def look_up(type, name)
        nominal, singleton = described(type)
        return :unknown unless nominal
        return any_of(%w[TrueClass FalseClass], name) if bare(nominal.name) == "Boolean"
        return :unknown if untrustworthy?(nominal, singleton)

        chain = @context.method_resolver.lookup_owners(nominal, singleton: singleton)
        source = source_method(nominal, name, singleton)
        found = nearest(chain, source, name)
        return :unknown if found && (behind_something_unknown?(nominal, singleton, found.owner) ||
                                     renamed_nearer?(nominal, name, singleton, found))
        return constructor(nominal, found) if singleton && name == "new"
        # An object that is a class nobody named: its `new` is anybody's.
        return :unknown if name == "new" && %w[Class Module].include?(bare(nominal.name))
        # `select` on a class that delegates by name is not `Kernel#select`.
        return :unknown if found && ROOTS.include?(bare(found.owner)) && !ROOTS.include?(bare(nominal.name)) &&
                           !enumerable?(nominal, singleton)
        return found if found
        # Nor does `Class` say what a class made at run time answers to:
        # `Class.new(Parent)` has whatever `Parent` has.
        return :unknown if %w[Class Module].include?(bare(nominal.name)) && !singleton
        # Rails' times answer `is_a?(Time)` and more methods than one.
        return :unknown if bare(nominal.name) == "Time" && @context.workspace_index.type_kind("::ActiveSupport::TimeWithZone")
        return by_model(nominal, name, singleton) if record?(nominal.name)
        return :unknown if chain.any? { |owner, on_singleton| Interpreter.method?(bare(owner), name, singleton: on_singleton) } ||
                           @context.method_resolver.alias_target(nominal, name, singleton: singleton) ||
                           elsewhere?(nominal, name, singleton)

        enumerable?(nominal, singleton) || absent_from_application?(nominal, name, singleton) ? :absent : :unknown
      end

      # Something nobody can read comes before `owner`, and may have the
      # method too: `included do` in a concern whose Active Support is not
      # installed is not `Module#included`.
      def behind_something_unknown?(nominal, singleton, owner)
        nearer = @context.hierarchy_index.ancestors(nominal.name, singleton: singleton)
                         .take_while { |entry| !entry.identified? || bare(entry.name) != bare(owner) }
        nearer.any? { |entry| !entry.identified? || !@context.method_resolver.accounted_for?(entry, @context.signatures) }
      end

      # `alias_method` in a class gives it another method than the one of
      # that name it includes.
      def renamed_nearer?(nominal, name, singleton, found)
        return false unless found.declaration&.symbol_id&.name == name

        @context.method_resolver.alias_target(nominal, name, singleton: singleton)&.overridden == false
      end

      def any_of(classes, name)
        classes.map { |klass| look_up(Types.core(klass), name) }.max_by { |found| found.is_a?(Method) ? 1 : 0 }
      end

      def described(type)
        return [Types.core("NilClass"), false] if type == Types::NIL
        return [Types.core("Proc"), false] if type.is_a?(Types::ProcType)

        subject, singleton = Types.class_object_lookup(type)
        nominal = Types.base_nominal(subject)
        [nominal && Types::Nominal.new(name: nominal.lookup_name, rooted: nominal.rooted), singleton]
      end

      # A name the workspace gives to two classes, or that the engine
      # matched to one nobody wrote.
      def untrustworthy?(nominal, singleton)
        return false if nominal.rooted
        # Written `RSpec` where only a `Shop::RSpec` is declared.
        return true if singleton && !@classes.heard_of?(nominal.name)

        index = @context.workspace_index
        index.guessed_type_name?(nominal.name) || Index::TypeNameResolution.substitution?(
          bare(nominal.name), index.resolve_type_name(bare(nominal.name)), @context.signatures
        )
      end

      # An Active Record class is as the running application describes it:
      # nothing in the source lists what its table gives it.
      def by_model(nominal, name, singleton)
        registry = @context.model_registry
        model = registry.model(bare(nominal.name))
        return :unknown if model.nil? || model.partial || model.instance_methods.include?("method_missing")

        api = registry.active_record_api
        names = singleton ? model.singleton_methods + api[:singleton] : model.instance_methods + api[:instance]
        names += model.columns.map(&:name) + model.associations.map(&:name) unless singleton
        names.include?(name) ? :unknown : :absent
      end

      # The first of the chain that has it, whether its source or its
      # signature is what says so.
      def nearest(chain, source, name)
        inherited = nil
        chain.each do |owner, on_singleton|
          signature = signature_at(owner, name, on_singleton)
          if source && bare(source.owner) == bare(owner)
            # The signatures Ruby ships describe some version of a gem; its
            # own source is the one installed.
            return source.with(signature: signature&.direct && projects_own?(owner) ? signature : nil)
          end

          next unless signature

          declared = Method.new(declaration: nil, signature: signature, owner: owner, visibility: :public, sole: true)
          return declared if signature.direct

          inherited ||= declared
        end
        source || inherited
      end

      def source_method(nominal, name, singleton)
        candidates = @context.method_resolver.resolve(receiver_type: nominal, name: name, context: { singleton: singleton })
        nearest = candidates.min_by(&:lookup_rank)
        return nil unless nearest

        declarations = nearest.declarations.map(&:last)
        # What a class object answers as an object -- `Kernel#load` -- is
        # often shadowed by something not declared the usual way.
        certain = declarations.length == 1 && !nearest.conditional && nearest.origin != :class_object
        declaration = declarations.first if certain
        Method.new(declaration: declaration, signature: nil, owner: nearest.owner, visibility: nearest.visibility,
                   sole: !declaration.nil?)
      end

      # Whose `new` takes what the class was created with.
      FACTORIES = %w[Struct Data].freeze
      ROOTS = %w[Object Kernel BasicObject].freeze

      # What `new` takes is what `initialize` takes, unless something
      # defines `new` itself.
      def constructor(nominal, found)
        owner = bare(found.owner) if found
        return :unknown if FACTORIES.include?(owner)
        return found if found && owner != "Class" && !ROOTS.include?(owner) && (found.declaration || found.signature.nil?)

        # `Class.new(Parent)`: from rbs 4.4 on, `Class` says what its own
        # `new` takes rather than what its `initialize` does.
        making_a_class = signature_at("Class", "new", true) if bare(nominal.name) == "Class"
        return found.with(signature: making_a_class) if found && found.declaration.nil? && making_a_class&.direct

        chain = @context.method_resolver.lookup_owners(nominal, singleton: false)
        initializer = nearest(chain, source_method(nominal, "initialize", false), "initialize")
        return :unknown unless initializer && enumerable?(nominal, false)
        # `Object`'s own, which takes nothing: whether that is all there is
        # shows only in a class whose source is here.
        return :unknown if initializer.signature && (core?(nominal) || chain.any? { |owner, _| reopened?(owner) }) &&
                           (ROOTS.include?(bare(initializer.owner)) || !initializer.signature.direct)

        initializer.with(visibility: :public)
      end

      def signature_at(owner, name, singleton)
        @context.signatures&.method_signatures(
          Index::SymbolId.new(kind: singleton ? :singleton_method : :instance_method,
                              owner: Index::SymbolId.qualify_owner(owner), name: name, discriminator: nil)
        )
      end

      # Whether every method of the class can be listed.
      def enumerable?(nominal, singleton)
        return false if ROOTS.include?(bare(nominal.name))
        return false if record?(nominal.name)
        @context.method_resolver.availability(receiver_type: nominal, name: "", context: { singleton: singleton },
                                              signatures: @context.signatures).absent? && !reopened_at_run_time?(nominal, singleton)
      end

      def record?(name) = @context.model_registry&.known_model?(bare(name))

      # A class Ruby or its standard library defines is one any gem may
      # have added to, so its methods are known once the gems are.
      def core?(nominal) = @context.workspace_index.class_declarations(nominal.name).empty?

      # The project's source adds to a class that is somebody else's.
      def reopened?(owner)
        name = bare(owner)
        return false if ROOTS.include?(name)

        name.start_with?("Gem::") || !Interpreter.loaded(name).nil? ||
          (@context.signatures&.declares?(name) == true && !projects_own?(owner))
      end

      def core_accounted_for? = @context.method_resolver.library_state == :complete && !@refined

      # Asked of the running application where there is one.
      def reopened_at_run_time?(nominal, singleton)
        registry = @context.ancestry_registry
        return false unless registry&.active?

        chain = @context.method_resolver.lookup_owners(nominal, singleton: singleton)
        chain.any? do |name, _|
          next false if @context.workspace_index.type_kind(name).nil? || @context.workspace_index.library_type?(name)

          entry = registry.entry(bare(name))
          registry.request(bare(name)) if entry.nil?
          entry.nil? || entry.status == :external ||
            (entry.status == :loaded && entry.foreign_ancestors.any? { |ancestor| !accounted_for?(ancestor) })
        end
      end

      # A class of the project's whose own source can be read, on gems whose
      # source cannot say everything: a controller, in an application whose
      # gems add to every controller as it boots. The application says what
      # the gems' part answers.
      def absent_from_application?(nominal, name, singleton)
        registry = @context.ancestry_registry
        return false unless registry&.active? && written_here?(nominal.name) && !record?(nominal.name)
        # What a module's methods can call is up to whatever includes it.
        return false if !singleton && @classes.module?(nominal.name)

        entries = @context.hierarchy_index.ancestors(nominal.name, singleton: singleton)
        return false if adds_when_included?(nominal) ||
                        entries.any? { |entry| entry.identified? && written_here?(entry.name) && @context.method_resolver.unreadable?(entry, singleton) }

        asked = asked_of_application(entries, registry)
        # Each is asked, so that one round trip answers for all.
        !asked.nil? && asked.map { |entry| surface(registry, entry)&.without?(name, singleton: entry.origin == :extend ? false : singleton) }.all?
      end

      # The part of a chain the application speaks for: what of it is not
      # written in the project, up to the first class that is inherited
      # from and is loaded -- what comes after is inherited through it.
      # nil while that is not known.
      def asked_of_application(entries, registry)
        asked = []
        entries.each do |entry|
          return nil unless entry.identified?

          written_here = written_here?(entry.name)
          if written_here
            known = registry.entry(bare(entry.name)) || registry.request(bare(entry.name)).then { return nil }
            return nil if known.status == :external
            next if known.status == :absent
          end
          asked << entry
          return asked if %i[self superclass].include?(entry.origin) || bare(entry.name) == "Object"
        end
        nil
      end

      def written_here?(name)
        index = @context.workspace_index
        !index.type_kind(name).nil? && !index.library_type?(name)
      end

      def surface(registry, entry)
        key = Runtime::Surface.key(bare(entry.name))
        registry.entry(key) || registry.request(key).then { nil }
      end

      # A gem's module whose `included` hook does something unreadable to
      # whatever includes it.
      def adds_when_included?(nominal)
        @context.hierarchy_index.ancestors(nominal.name).any? do |entry|
          %i[include prepend].include?(entry.origin) && entry.identified? &&
            @context.workspace_index.open_surface?(entry.name, kind: :included_hook)
        end
      end

      # A class signature of a library is not proof that all it adds is in it.
      def accounted_for?(name)
        !@context.workspace_index.type_kind("::#{name}").nil? || @context.hierarchy_index.gem_index.knows?(name) ||
          @context.signatures&.declared_outside_stdlib?(name) == true
      end

      # A method a descendant defines: the receiver may be one.
      def elsewhere?(nominal, name, singleton)
        return true if Signatures::Environment.universal_ruby_name?(name)

        kind = singleton ? :singleton_method : :instance_method
        @context.workspace_index.method_owners(name, kind: kind).any? do |owner|
          if @classes.module?(owner) then @context.hierarchy_index.mixed_into_descendant?(owner, nominal.name)
          else @classes.descends?(owner, nominal.name) != false
          end
        end
      end

      # --- a bare name that is nothing -----------------------------------

      # `valeu` where `value` was meant, outside a class: in one, the class
      # is what lacks the method, and that is reported as such. A script
      # another program evaluates has names of its own, so only a plain
      # Ruby file is asked, and only where `self` is still the top level's.
      def undefined_names(sites)
        return [] unless @document.uri.to_s.end_with?(".rb") && @context.method_resolver.library_state == :complete

        sites.filter_map do |site|
          name = site.node.name.to_s
          next if @tested_names.include?(name) || site.rescued || !self_known?(site, name) || top_level_name?(name)

          finding("undefined-name", "undefined local variable or method `#{name}`", range_of(site.node))
        end
      end

      def top_level_name?(name)
        object = Types.core("Object")
        found = look_up(object, name)
        found.is_a?(Method) || Signatures::Environment.universal_ruby_name?(name)
      end

      # --- whether it takes what it is given ----------------------------

      def misuse(site, method)
        return [private_call(site)] if hidden?(site, method)
        return [] unless method.sole

        shape = method.declaration ? against_declaration(site, method.declaration) : []
        return shape if shape.any?
        return [] unless method.signature && (core_accounted_for? || projects_own?(method.owner))

        against_signature(site, method.signature)
      end

      def projects_own?(owner)
        @context.signatures&.declared_elsewhere?(owner) == false
      end

      def hidden?(site, method)
        return false unless method.visibility == :private && site.node.receiver && !site.node.receiver.is_a?(Prism::SelfNode)

        # A subclass may have made it public in a way that is not read, and
        # what a class object has as an object is often there twice.
        nominal, singleton = described(site.receiver)
        return false if nominal.nil? || (singleton && ROOTS.include?(bare(method.owner)))

        bare(method.owner) == bare(nominal.name) || enumerable?(nominal, singleton)
      end

      def private_call(site)
        finding("private-method", "`#{site.node.name}` is private", range_of(site.node))
      end

      def against_declaration(site, declaration)
        # One of its objects may have been given another method in front.
        owner = declaration.symbol_id.owner
        return [] if @context.workspace_index.open_surface?(owner, kind: :extends_itself)

        call = site.call
        parameters = declaration.parameters
        return [] if parameters.nil? || call.splat || forwards?(parameters)
        return [] if call.keyword_splat && parameters.none? { |p| %i[keyword keyword_optional keyrest].include?(p.kind) }

        keywords = parameters.select { |p| %i[keyword keyword_optional].include?(p.kind) }
        takes_keywords = keywords.any? || parameters.any? { |p| p.kind == :keyrest }
        passed = call.positionals.length + (!takes_keywords && call.keywords.any? ? 1 : 0)
        required = parameters.count { |p| p.kind == :required }
        maximum = parameters.any? { |p| p.kind == :rest } ? nil : required + parameters.count { |p| p.kind == :optional }
        unless passed >= required && (maximum.nil? || passed <= maximum)
          return [wrong_count(site.node, required, maximum, passed, positional: takes_keywords)]
        end

        takes_keywords ? against_keywords(site, keywords, parameters) : []
      end

      def forwards?(parameters) = parameters.any? { |p| p.name.to_s == "..." }

      def against_keywords(site, keywords, parameters)
        return [] if site.call.keyword_splat

        given = site.call.keywords.keys.map(&:to_s)
        absent = keywords.select { |p| p.kind == :keyword }.map { |p| p.name.to_s } - given
        return [missing_keywords(site.node, absent)] if absent.any?
        return [] if parameters.any? { |p| p.kind == :keyrest }

        (given - keywords.map { |p| p.name.to_s }).map { |name| unknown_keyword(site.node, name) }
      end

      def against_signature(site, signature)
        call = site.call
        overloads = signature.overloads
        return [] if TAKES_MORE_THAN_DECLARED.include?([bare(signature.symbol_id.owner), signature.symbol_id.name.to_s])
        return [] if call.splat || call.keyword_splat || overloads.empty?

        fitting = overloads.select { |overload| fits?(overload, call) }
        return wrong_shape(site, overloads) if fitting.empty?
        return [] if COERCING.include?(call.name.to_s)

        wrong_type(site, fitting)
      end

      def fits?(overload, call)
        count = call.positionals.length
        count += 1 if call.keywords.any? && takes_no_keywords?(overload)
        minimum, maximum = positional_range(overload)
        count >= minimum && (maximum.nil? || count <= maximum)
      end

      def takes_no_keywords?(overload)
        overload.required_keywords.empty? && overload.optional_keywords.empty? && overload.rest_keyword.nil?
      end

      def positional_range(overload)
        minimum = overload.required_positionals.length + overload.trailing_positionals.length
        [minimum, overload.rest_positional ? nil : minimum + overload.optional_positionals.length]
      end

      def wrong_shape(site, overloads)
        ranges = overloads.map { |overload| positional_range(overload) }
        maximum = ranges.map(&:last).then { |all| all.include?(nil) ? nil : all.max }
        [wrong_count(site.node, ranges.map(&:first).min, maximum, site.call.positionals.length)]
      end

      # The first argument no overload takes.
      def wrong_type(site, overloads)
        arguments = site.node.arguments&.arguments || []
        site.call.positionals.each_with_index do |actual, index|
          declared = overloads.map { |overload| @compatibility.pair(overload, site.call.positionals)[index]&.first }
          next if declared.include?(nil) || Types.uncertain?(actual) || unheard_of?(actual)
          next unless declared.all? { |type| never_takes?(type, actual) }
          next if coerced?(site, actual)

          return [mismatch(site.node, arguments[index], declared, actual, index)]
        end
        []
      end

      # `3 * money` is `money.coerce(3)`: only a class known not to have
      # one is wrong.
      # One branch the parameter takes is enough to say nothing.
      def never_takes?(declared, actual)
        members = actual.is_a?(Types::Union) ? actual.members : [actual]
        members.all? { |member| @compatibility.assignable?(declared, member) == :no }
      end

      def coerced?(site, actual)
        return false unless ARITHMETIC.include?(site.call.name.to_s)

        receiver, = described(site.receiver)
        receiver && @classes.descends?(receiver.name, "Numeric") != false && method_of(actual, "coerce") != :absent
      end

      # A constant nothing declares is read as the class of its name, and
      # may be anything.
      def unheard_of?(type)
        return false unless Types.class_object?(type)

        name = Types.base_nominal(type.type_arg)&.name
        name.nil? || (@context.workspace_index.type_kind(name).nil? && @context.signatures&.ancestors(
          Index::SymbolId.qualify_owner(name)
        ).to_a.empty?)
      end

      def mismatch(node, argument, declared, actual, position)
        expected = declared.map { |type| spelled(type) }.uniq
        expected = expected.length > 3 ? "something else" : expected.join(" or ")
        given = actual == Types::NIL ? "nil" : plain(actual).to_s
        finding("argument-type", "`#{node.name}` expects #{expected} here, but #{given} is given",
                Index::SourceLocation.to_range(argument.location, @lines),
                evidence: { expected: expected, actual: given, position: position })
      end

      # `int` and `string` are RBS's names for what converts to one.
      def spelled(type)
        text = Types.display(type.is_a?(Types::Generic) ? plain(type) : type)
        { "int" => "Integer", "string" => "String", "path" => "String", "real" => "a number",
          "_ToS" => "String" }.fetch(text, text)
      end

      # --- wording ------------------------------------------------------

      def wrong_count(node, required, maximum, passed, positional: false)
        count = if maximum.nil? then "at least #{required}"
                elsif required == maximum then required.to_s
                else "#{required}..#{maximum}"
                end
        plural = [required, maximum || required].max == 1 && count != "0..1" ? "" : "s"
        finding("argument-count",
                "`#{node.name}` takes #{count}#{" positional" if positional} argument#{plural}, but #{passed} given",
                range_of(node), evidence: { required: required, maximum: maximum, passed: passed })
      end

      def missing_keywords(node, names)
        finding("argument-count", "`#{node.name}` needs the keyword#{"s" if names.length > 1} " \
                                  "#{names.map { |name| "`#{name}:`" }.join(", ")}", range_of(node))
      end

      def unknown_keyword(node, name)
        pair = node.arguments.arguments.last.elements.grep(Prism::AssocNode).find do |element|
          element.key.is_a?(Prism::SymbolNode) && element.key.unescaped == name
        end
        finding("argument-count", "`#{node.name}` takes no keyword `#{name}:`",
                pair ? Index::SourceLocation.to_range(pair.key.location, @lines) : range_of(node))
      end

      def finding(code, message, range, evidence: {})
        Finding.new(code: code, message: message, range: range, severity: :warning, confidence: :high,
                    evidence: evidence, generation: @context.generation)
      end

      def range_of(node) = Index::SourceLocation.to_range(node.message_loc || node.location, @lines)

      def bare(name) = Index::SymbolId.bare_name(name.to_s)

      # The calls of a document in source order, with what about their
      # surroundings changes the question.
      class SiteCollector < Prism::Visitor
        attr_reader :sites, :tested_names, :asked_names, :refined, :bare_names, :tested_values

        SELF_KEEPING = %i[
          each each_with_index each_with_object each_pair each_key each_value each_slice each_cons each_entry map
          flat_map collect filter_map select filter reject find detect find_all partition group_by sort_by min_by max_by
          sum reduce inject any? all? none? one? count times upto downto step loop tap then yield_self zip to_h
          transform_values transform_keys delete_if keep_if fetch sort uniq take_while drop_while index find_index
          each_char each_line each_byte open synchronize map! select! reject! chunk_while slice_when
          cycle reverse_each sum tally_by with_index with_object
        ].to_set.freeze

        def initialize(analysis)
          super()
          @analysis = analysis
          @sites = []
          @bare_names = []
          @top_level = true
          @tested_names = Set.new
          @asked_names = Set.new
          @rescued = false
          @self_known = true
          # Whether a `def` here is a method of something known.
          @definer_known = true
          # `row[:to]`, `user.owner`: what the file asks the class of.
          @tested_values = Set.new
        end

        def visit_call_node(node)
          note_test(node)
          note_tested_value(node.receiver) if %i[is_a? kind_of? instance_of?].include?(node.name)
          @refined ||= node.receiver.nil? && node.name == :using
          receiver, call = @analysis.call_at(node)
          @sites << Site.new(node: node, receiver: receiver, call: call, rescued: @rescued, self_known: @self_known) if call
          @bare_names << @sites.last if call && node.variable_call? && @top_level && @self_known && @sites.last.node.equal?(node)
          node.receiver&.accept(self)
          node.arguments&.accept(self)
          node.block&.then { |block| within_block(node) { block.accept(self) } }
        end

        def visit_begin_node(node)
          before = @rescued
          @rescued ||= rescues_missing_method?(node.rescue_clause)
          super
        ensure
          @rescued = before
        end

        def visit_rescue_modifier_node(node)
          before = @rescued
          @rescued = true
          super
        ensure
          @rescued = before
        end

        def visit_case_node(node)
          note_tested_value(node.predicate) if node.conditions.any? { |clause| clause.conditions.any? { |test| test.is_a?(Prism::ConstantReadNode) || test.is_a?(Prism::ConstantPathNode) } }
          super
        end

        def visit_def_node(node)
          return in_type { super } if node.receiver.is_a?(Prism::LocalVariableReadNode)

          with_self(@definer_known) { super }
        end

        def visit_lambda_node(node) = with_self(@self_known && :lambda) { super }
        def visit_class_node(node) = in_type { super }
        def visit_module_node(node) = in_type { super }
        def visit_singleton_class_node(node) = in_type { super }

        # `defined?(x.y)` asks; it does not call.
        def visit_defined_node(node)
          @tested_names << node.value.name.to_s if node.value.is_a?(Prism::CallNode)
        end

        private

        def in_type(&)
          before = [@top_level, @definer_known]
          @top_level = false
          @definer_known = true
          with_self(true, &)
        ensure
          @top_level, @definer_known = before
        end

        def with_self(known)
          before = @self_known
          @self_known = known
          yield
        ensure
          @self_known = before
        end

        def within_block(node, &)
          return yield if SELF_KEEPING.include?(node.name)
          return with_self(@self_known && :lambda, &) if %i[lambda proc].include?(node.name)
          return in_type { with_self(false, &) } if opens_class?(node)

          before = @definer_known
          @definer_known = false
          with_self(false, &)
        ensure
          @definer_known = before unless before.nil?
        end

        # `Point = Struct.new(:x) do`, `Order.class_eval do`
        def opens_class?(node)
          %i[new define].include?(node.name) && %w[Class Module Struct Data].include?(node.receiver&.slice&.delete_prefix("::")) ||
            (node.receiver && %i[class_eval class_exec module_eval module_exec].include?(node.name))
        end

        def note_tested_value(node)
          @tested_values << node.slice if node.is_a?(Prism::CallNode)
        end

        # A file that asks whether something answers a name knows it may not.
        def note_test(node)
          # Asked of `self`, it is about the branch it guards.
          return if node.name == :respond_to? && (node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode))
          return unless %i[respond_to? method_defined? instance_method allow receive receive_messages stub undef_method
                           refine].include?(node.name)

          (node.arguments&.arguments || []).each do |argument|
            case argument
            when Prism::SymbolNode, Prism::StringNode
              (node.name == :respond_to? ? @asked_names : @tested_names) << argument.unescaped
            end
          end
        end

        def rescues_missing_method?(clause)
          while clause
            names = clause.exceptions.map(&:slice)
            return true if names.intersect?(%w[NoMethodError NameError StandardError Exception ArgumentError TypeError])
            return true if names.empty? && clause.statements.nil?

            clause = clause.subsequent
          end
          false
        end
      end
      private_constant :SiteCollector
    end
  end
end
