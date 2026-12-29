# frozen_string_literal: true

require "rbs"
require_relative "../types"
require_relative "../index/symbol_id"
require_relative "../index/source_location"
require_relative "signature_method"
require_relative "type_converter"
require_relative "rbi_parser"

module Ovallsp
  module Signatures
    # Loads RBS signatures -- Ruby stdlib, a project's `sig/` directory, and
    # (best-effort) Gem RBS reachable from a Bundler environment -- and
    # answers method-signature/ancestor queries against them
    # (docs/design/tasks/012-rbs-rbi-and-external-signatures.md).
    #
    # Every failure mode in #load degrades rather than raises: a broken
    # project RBS file, a missing rbs_collection, an unreachable Gem --
    # none of them may stop Ruby source parsing/inference elsewhere in the
    # server ("RBS/RBIロード失敗でRuby source解析を停止しない"). Diagnostics
    # collect *what* was skipped so a caller (e.g. explainType evidence) can
    # still explain the gap.
    #
    # Definitions are built lazily per symbol_id and memoized -- stdlib
    # alone is thousands of classes; eagerly building every one of them at
    # #load time would make every project's cold-start pay for types it
    # will never query.
    class Environment
      # **A chain that could not be built is not an absent chain.**
      # `AncestorBuilder` raises when a project's own RBS `include`s an
      # interface no loaded signature declares -- `include _ToJson`,
      # declared in `stdlib/json/0/json.rbs`, which `#build_loader` never
      # adds. Swallowing that into `[]` made it identical to the value a
      # type RBS has never heard of produces, and the chain contains the
      # class *itself*, so every method the class declares vanished with
      # it. One line of RBS turned `App::Key#digest` into
      # "App::Key has no method named `digest`" (`024.223`).
      #
      # The value is an ordinary empty Array, so a caller that only adds
      # to a set of reachable names keeps working and keeps reading it as
      # *less* knowledge. A caller that is about to conclude something
      # from the emptiness asks `.unavailable?` and declines instead --
      # the same shape as `Engine#rbs_known_constant?` failing towards
      # "known", and the same trick as asking a returned cref whether a
      # frame was opened rather than re-deriving it.
      UNAVAILABLE = [].freeze

      # Identity, not equality: `[] == UNAVAILABLE` is true and would make
      # every genuinely-unknown type look like a failure.
      def self.unavailable?(value) = value.equal?(UNAVAILABLE)

      def initialize
        @mutex = Mutex.new
        @generation = 0
        @diagnostics = []
        @method_cache = {}
        @ancestor_cache = {}
        @member_name_cache = {}
        @type_parameter_cache = {}
        reset_name_caches
        @rbs_environment = nil
        @definition_builder = nil
        @definition_cache = {}
        @rbi_methods = {}
      end

      def generation
        @mutex.synchronize { @generation }
      end

      def diagnostics
        @mutex.synchronize { @diagnostics.dup }
      end

      # `bundle_context` is anything responding to #each yielding Gem RBS
      # signature directories to additionally load (e.g. a Bundler
      # environment's resolved gem paths under `sig/` or an
      # rbs_collection.yaml's resolved sources) -- deliberately loosely
      # typed so a caller with no Bundler integration yet can pass nil.
      def load(workspace_root:, bundle_context: nil)
        @mutex.synchronize do
          diagnostics = []
          env = load_environment(workspace_root, bundle_context, diagnostics)

          @rbs_environment = env
          # Kept so provenance can tell the project's own signatures from
          # a library's: `#assertable_roots` trusts core and this, and
          # nothing else (`024.321`).
          @workspace_root = workspace_root && File.expand_path(workspace_root)
          @assertable_roots = nil
          @core_declared = nil
          @definition_builder = RBS::DefinitionBuilder.new(env: env)
          @definition_cache = {}
          @rbi_methods = load_rbi_methods(workspace_root, diagnostics)
          @diagnostics = diagnostics
          @method_cache = {}
          @ancestor_cache = {}
          @member_name_cache = {}
          @type_parameter_cache = {}
          reset_name_caches
          @generation += 1
        end
      end

      # A broken project/Gem RBS file makes RBS::EnvironmentLoader#load
      # raise for the *whole* combined load (RBS doesn't isolate failures
      # per-source) -- so on failure this retries with stdlib alone,
      # guaranteeing stdlib method resolution survives a broken project
      # sig/ file rather than silently losing everything
      # ("stdlib methodの戻り値がUnknownで途切れない" must hold even when a
      # project/Gem signature is broken). Only if even the stdlib-only
      # load fails (should not happen in practice) does this fall back to
      # a bare empty environment.
      def load_environment(workspace_root, bundle_context, diagnostics)
        loader = build_loader(workspace_root, bundle_context, diagnostics)
        env = RBS::Environment.new
        loader.load(env: env)
        env.resolve_type_names
      rescue StandardError => e
        diagnostics << { severity: :error, message: "failed to load RBS environment: #{e.message}", location: nil }
        # What a gem ships must not cost the project its own signatures.
        bundle_context.to_a.empty? ? load_stdlib_only(diagnostics) : load_environment(workspace_root, nil, diagnostics)
      end

      # The libraries come too, or this fallback's own header -- "stdlib
      # method resolution survives a broken project sig/" -- becomes false
      # for every library the moment `024.321` added them.
      def load_stdlib_only(diagnostics)
        env = RBS::Environment.new
        loader = RBS::EnvironmentLoader.new
        add_stdlib_libraries(loader)
        loader.load(env: env)
        env.resolve_type_names
      rescue StandardError => e
        diagnostics << { severity: :error, message: "failed to load even stdlib-only RBS environment: #{e.message}",
                          location: nil }
        RBS::Environment.new.resolve_type_names
      end

      # The libraries RBS describes itself.
      def stdlib_library_names
        RBS::Repository.new.gems.keys.map(&:to_s).sort
      rescue StandardError
        # An empty list is core-only, which is what shipped before this
        # and is the safe direction. It cannot be silent: `#load` records
        # a diagnostic when the environment it produces is short.
        []
      end

      # Returns a SignatureMethod (one per symbol_id, packing every RBS
      # `overload` into its own Overload) or nil if the owning type isn't
      # known to the loaded environment, or it has no such method.
      # **`fetch` with a block, not `||=`, because the answer is usually
      # `nil` and `||=` does not remember one.**
      #
      # `#build_signature_method` answers `nil` for every name the type
      # does not declare, and that is precisely what the undefined-method
      # check asks about — it is the question that check exists to
      # answer. So each such ask missed the cache for ever and rebuilt
      # the owner's whole RBS definition. Counted over one `analyze` of
      # Ruby 3.4.10's `net/http.rb`: 76,365 builds for 42 distinct
      # (type, singleton) pairs, 62,644 of them `::HTTP`'s singleton
      # side, every one through here. `024.45`.
      #
      # The header above this class said definitions were "memoized" and
      # meant it; what it did not say is that the memo could only hold an
      # answer that was not `nil`.
      def method_signatures(symbol_id)
        @mutex.synchronize do
          @rbi_methods[symbol_id] ||
            @method_cache.fetch(symbol_id) { @method_cache[symbol_id] = build_signature_method(symbol_id) }
        end
      end

      # Ordered ancestor names (most specific first) for a fully-qualified
      # type name (e.g. "::String"), or [] if the type isn't known to the
      # loaded environment.
      #
      # A third answer is `UNAVAILABLE` -- also empty, so nothing that
      # merely adds names needs to change, but `.unavailable?` tells it
      # apart from the `[]` above. Anything about to conclude "not
      # declared anywhere" from an empty chain must ask (`024.223`).
      def ancestors(type_name)
        @mutex.synchronize { @ancestor_cache[type_name] ||= compute_ancestors(type_name) }
      end

      # Whether the loaded signatures declare `name`. Four callers derived
      # this from `!ancestors(...).empty?`, and each had to remember two
      # things the chain does not tell them: to qualify the name first,
      # and that one of the empty chains is the sentinel above. Two of
      # them forgot the second, so a class the project's own `sig/`
      # declares read as a name signatures have never heard of --
      # `024.246` and `024.247`. Both decisions live here now, so a reader
      # that forgets cannot be the reason a declared name looks absent.
      #
      #   true  -- declared, and the chain was built, so what the type
      #            contributes can be enumerated.
      #   nil   -- declared, and the chain could not be built (`024.223`).
      #            **Not an absence.** Nothing can say what this type
      #            contributes, so the caller has to choose which way it
      #            declines rather than being handed one.
      #   false -- the signature set has never heard of this name.
      #
      # Three answers rather than two because the questions the callers
      # ask have opposite safe directions -- "is this constant known"
      # must fail towards *known*, "is this receiver's surface complete"
      # must fail towards *incomplete* -- so no single boolean is safe
      # for both. What the third value buys over the sentinel is that
      # neither `== true` nor `!= false` can be written by accident,
      # which `[] == UNAVAILABLE` could.
      def declares?(name)
        chain = ancestors(Index::SymbolId.qualify_owner(name))
        return nil if Environment.unavailable?(chain)

        !chain.empty?
      end

      # **Declared somewhere other than a stdlib library** -- Ruby's core,
      # the project's own `sig/`, or an RBI. Same three answers as
      # `#declares?`, and the same meanings.
      #
      # `024.321` loaded all 61 stdlib libraries so hover, completion and
      # definition could answer about `JSON`, `Date` and the rest. That is
      # a widening of what can be *answered from*. It must not be a
      # widening of what can be *asserted against*, and the difference is
      # not a matter of taste -- each of these was driven, and each is a
      # silence that became a wrong report when `declares?` alone decided:
      #
      #   include Singleton   `.instance` reported as a typo. RBS writes
      #                       it `def self.instance` on the module and
      #                       cannot express the `included` hook that puts
      #                       it on the class.
      #   include Open3       `popen2e` reported. Ruby 3.4.10 has it; RBS
      #                       4.0.3 omits it, with `pipeline*`.
      #   Shellwords.escape   a `Pathname` argument reported as wrong.
      #                       `shellwords.rbs` says `(String str)`; the
      #                       implementation calls `to_s`.
      #
      # Core signatures earn the trust by being the ones this engine has
      # always asserted from; library signatures have not been measured
      # and demonstrably lag the runtime. So a library may answer and may
      # not judge.
      #
      # `nil` -- declared, chain unbuildable -- is carried through
      # unchanged, because a caller that must decline on `nil` must still
      # decline for the same reason (`024.223`).
      def declared_outside_stdlib?(name)
        declared = declares?(name)
        return declared unless declared == true

        return nil unless assertable_roots

        assertably_declared?(Index::SymbolId.qualify_owner(name))
      end

      # Whether Ruby, its standard library or a gem's signatures declare
      # `name`: a class other code than the workspace's may add to.
      def declared_elsewhere?(name)
        type_name = rbs_type_name(Index::SymbolId.qualify_owner(name))
        paths = type_name ? declaration_paths(type_name) : []
        paths.any? { |path| @workspace_root.nil? || !path.start_with?("#{@workspace_root}/") }
      end

      # Every method name (including inherited ones) starting with
      # `prefix`, for completion against a receiver whose type has no
      # source declaration to complete against (Task 013's "RBS/Gem
      # methods" completion source) — [] if the type isn't known.
      def member_names(type_name, prefix: "", singleton: false, public_only: false)
        @mutex.synchronize do
          key = [type_name, singleton, public_only]
          names = (@member_name_cache[key] ||= compute_member_names(type_name, singleton, public_only))
          # `select` would build a new Array and lose the sentinel's
          # identity, turning "could not look" back into "no members".
          next names if Environment.unavailable?(names)

          names.select { |name| name.start_with?(prefix) }
        end
      end

      def type_parameters(type_name)
        @mutex.synchronize do
          @type_parameter_cache[type_name] ||= begin
            type = rbs_type_name(type_name)
            definition = type && build_definition(type, singleton: false)
            definition ? definition.type_params.map(&:to_s) : []
          end
        end
      rescue StandardError
        []
      end

      # The declared type of a constant that is not a class -- `ENV`,
      # `Math::PI`, `RUBY_VERSION` -- or nil when RBS declares none.
      def constant_type(name)
        @mutex.synchronize do
          @constant_type_cache.fetch(name) { @constant_type_cache[name] = compute_constant_type(name) }
        end
      end

      def global_names = @mutex.synchronize { @rbs_environment ? @rbs_environment.global_decls.keys.map(&:to_s) : [] }

      def global_type(name)
        @mutex.synchronize do
          declared = @rbs_environment&.global_decls&.[](name.to_sym)
          declared && TypeConverter.convert(declared.decl.type)
        end
      rescue StandardError
        nil
      end

      # What a type alias such as `int` or `boolish` stands for. nil for a
      # name that is not an alias.
      def expand_alias(name)
        @mutex.synchronize do
          @alias_cache.fetch(name) { @alias_cache[name] = compute_alias(name) }
        end
      end

      # The methods an interface such as `_ToStr` asks for; nil for a name
      # that is not an interface.
      def interface_method_names(name)
        @mutex.synchronize do
          @interface_cache.fetch(name) { @interface_cache[name] = compute_interface_method_names(name) }
        end
      end

      # Whether an absolute constant -- a class, a module, another name for
      # one, or a value -- is declared.
      def constant?(name)
        type_name = rbs_type_name(Index::SymbolId.qualify_owner(name))
        return false unless type_name && @rbs_environment

        [@rbs_environment.class_decls, @rbs_environment.class_alias_decls,
         @rbs_environment.constant_decls].any? { |declared| declared.key?(type_name) }
      end

      # The constants declared directly in `holder` (nil for the top level)
      # whose name starts with `prefix`, as [name, kind].
      def constants_under(holder, prefix)
        names = @mutex.synchronize { (@constants_by_holder ||= group_constants).fetch(holder.to_s, []) }
        names.select { |name, _| name.downcase.start_with?(prefix.downcase) }
      end

      # Where a constant is declared, or nil.
      def declaration_location(name)
        @mutex.synchronize do
          type_name = rbs_type_name(Index::SymbolId.qualify_owner(name)) or next nil
          entry = @rbs_environment&.class_decls&.[](type_name)
          declaration = entry ? primary_declaration(entry) : @rbs_environment&.constant_decls&.[](type_name)&.decl
          location_of(declaration&.location)
        end
      rescue StandardError
        nil
      end

      # The class a class alias (`Mutex = Thread::Mutex`) names, bare.
      def aliased_class_name(name)
        @mutex.synchronize do
          type_name = rbs_type_name(Index::SymbolId.qualify_owner(name))
          next nil unless type_name && @rbs_environment&.class_alias_decls&.key?(type_name)

          TypeConverter.simple_name(@rbs_environment.normalize_module_name(type_name))
        end
      rescue StandardError
        nil
      end

      # Names the interpreter gives *every* object that the signature
      # set does not declare on `::Object` (`024.91` shape D). Each was
      # reported as missing on the user's own class -- a gap in this
      # engine's signature set, stated as an assertion about somebody's
      # code, which is the shape section 0 ranks worst.
      #
      # Taken from Ruby, per the expected-value rule, and from RBS:
      #
      #     $ ruby --disable-gems --disable-did_you_mean -e \
      #         'puts (Object.private_instance_methods + Object.instance_methods).size'
      #     122
      #     ruby=3.4.10 rbs=4.0.3
      #     (bare Ruby's names) - (RBS ::Object's) => ["iterator?", "set_trace_func", "trap"]
      #
      # **Derived with no gem loaded, deliberately.** A first version
      # asked this process's own `Object` and got nineteen names rather
      # than three: `json` puts `to_json` there, `uri` puts `URI`, `pp`
      # puts `pretty_inspect`. Declining on those would be this engine
      # guessing that the user's project loads whatever *it* happens to
      # load. What a gem defines is `024.R7`'s question, answered by
      # indexing the gems rather than inferred from in here -- and
      # replacing a guess with an index is the direction, so a fix for
      # one gap may not smuggle a guess about another one in with it.
      #
      # What is left is only core Ruby: names no gem can supply, no index
      # can discover, and every object has had since the process started.
      # `object_signature_gap_spec.rb` re-derives both sides in a
      # subprocess and fails if a new Ruby or a new RBS moves either,
      # which is what keeps a written list from going stale.
      #
      # **One-directional, which is why it is safe to apply at all.** It
      # can only remove a report, and only for a name Ruby genuinely
      # gives every object -- so it cannot silence a typo, a typo not
      # being such a name. `024.13` proposed declining on a *proxy*
      # instead ("the workspace reopens a foreign class"); measured, that
      # took four real typo reports with it, and was reverted.
      # **The gap is a function of the Ruby, so it is keyed by the Ruby.**
      # It was one written list, and Ruby 4.0 put a fourth name on `Object`
      # that RBS does not declare -- so the non-gating 4.0 job reported
      # `instance_variables_to_inspect` as a method the user's own class
      # does not have, which is exactly what `trap` did before `024.239`.
      # A single list cannot be right for both: adding the 4.0 name on 3.4
      # would decline a report for a name 3.4's `Object` genuinely lacks.
      #
      # Each row is measured rather than guessed. The row for the running
      # Ruby is re-derived on every suite run by
      # `object_signature_gap_spec.rb`, in a subprocess with no gems, and
      # fails if it moves; the 4.0 row came from that example failing on
      # the 4.0 job and saying precisely what the difference was:
      #
      #     expected: ["iterator?", "set_trace_func", "trap"]
      #          got: ["instance_variables_to_inspect", "iterator?",
      #                "set_trace_func", "trap"]
      #
      # `024.288`.
      UNIVERSAL_RUBY_NAMES_BY_MINOR = {
        "3.3" => %w[iterator? set_trace_func trap],
        "3.4" => %w[iterator? set_trace_func trap],
        "4.0" => %w[instance_variables_to_inspect iterator? set_trace_func trap]
      }.freeze

      # **An unlisted Ruby gets the union, and the direction is chosen
      # rather than defaulted.** The two ways of being wrong here are not
      # equal: a name in the list that this Ruby lacks costs one true
      # report, and a name missing from it costs a *false* one on every
      # class in the workspace. Section 0 ranks the false report worse, so
      # the fallback errs towards silence. It is a fallback and not a
      # policy -- the spec fails on an unlisted Ruby until a row is added,
      # because a union is not a measurement.
      def self.universal_ruby_names_for(minor)
        UNIVERSAL_RUBY_NAMES_BY_MINOR.fetch(minor) { UNIVERSAL_RUBY_NAMES_BY_MINOR.values.flatten.uniq.sort }
      end

      UNIVERSAL_RUBY_NAMES = universal_ruby_names_for(RUBY_VERSION[/\A\d+\.\d+/]).freeze

      # Not asked per receiver: everything inherits from `Object`, so a
      # name in the gap is present on whatever branch a report would name.
      def self.universal_ruby_name?(name) = UNIVERSAL_RUBY_NAMES.include?(name)

      private

      def group_constants
        environment = @rbs_environment or return {}
        declared = environment.class_decls.map { |name, entry| [name, entry.is_a?(RBS::Environment::ModuleEntry) ? :module : :class] } +
                   environment.class_alias_decls.keys.map { |name| [name, :class] } +
                   environment.constant_decls.keys.map { |name| [name, :constant] }
        declared.group_by { |name, _| name.namespace.to_s.delete_prefix("::").delete_suffix("::") }
                .transform_values { |names| names.map { |name, kind| [name.name.to_s, kind] } }
      end

      def reset_name_caches
        @constants_by_holder = nil
        @constant_type_cache = {}
        @alias_cache = {}
        @interface_cache = {}
      end

      def compute_constant_type(name)
        type_name = rbs_type_name(Index::SymbolId.qualify_owner(name))
        declared = type_name && @rbs_environment&.constant_decls&.[](type_name)
        declared && TypeConverter.convert(declared.decl.type)
      rescue StandardError
        nil
      end

      def compute_alias(name)
        type_name = rbs_type_name(Index::SymbolId.qualify_owner(name))
        declared = type_name && @rbs_environment&.type_alias_decls&.[](type_name)
        return nil unless declared && declared.decl.type_params.empty?

        TypeConverter.convert(declared.decl.type)
      rescue StandardError
        nil
      end

      def compute_interface_method_names(name)
        type_name = rbs_type_name(Index::SymbolId.qualify_owner(name))
        return nil unless type_name && @rbs_environment&.interface_decls&.key?(type_name)

        @definition_builder.build_interface(type_name).methods.keys.map(&:to_s)
      rescue StandardError
        nil
      end

      def build_loader(workspace_root, bundle_context, diagnostics)
        loader = RBS::EnvironmentLoader.new
        add_stdlib_libraries(loader)
        add_project_sig(loader, workspace_root, diagnostics)
        add_gem_signatures(loader, bundle_context, diagnostics)
        loader
      end

      # **Every stdlib library RBS ships** (`024.321`).
      #
      # `RBS::EnvironmentLoader.new` loads Ruby's *core* and nothing else,
      # so `String` and `Hash` were described and `JSON`, `Date`, `URI`,
      # `Logger`, `CSV` and `Digest` were names this engine had never
      # heard of. Hover, completion and go-to-definition answered nothing
      # across most of the standard library.
      #
      # Measured before choosing "all": core alone is 0.06 s and 334
      # class/module declarations; core plus all 61 is 0.16 s and 938.
      # Resident memory is the cost a load-time figure hides -- +17.7 MB
      # becomes +39.3 MB per environment, and this loads again on root
      # adoption and on every `sig/` change.
      #
      # **What this does NOT do is widen what may be asserted.** A library
      # signature is good enough to answer *from* and not good enough to
      # judge *against*: RBS cannot express an `included` hook, so
      # `include Singleton` would make `.instance` a reported typo, and
      # RBS 4.0.3 omits `Open3.popen2e` and types `Shellwords.escape` as
      # taking a `String` where Ruby takes anything with `to_s`. Each of
      # those was driven and each turned a silence into a wrong report.
      # `#declared_outside_stdlib?` is the predicate the two asserting
      # readers use instead; see it below.
      #
      # `RBS::Repository#gems.keys` rather than a directory listing: same
      # 61 names, asked of the API, so a change in RBS's layout is not a
      # silent empty list.
      def add_stdlib_libraries(loader)
        stdlib_library_names.each { |library| loader.add(library: library, version: nil) }
      end

      # **Where a declaration may be asserted from**: Ruby's own core
      # signatures, and the project's own `sig/`. Everything else -- RBS's
      # stdlib directory, and a bundled gem that ships signatures in its
      # own `sig/` -- may be answered from and not judged against.
      #
      # Stated as the two roots that *are* trusted rather than the one
      # that is not, because the untrusted set has more than one home:
      # `bigdecimal` puts `String#to_d` in its own gem `sig/`, nowhere
      # near RBS's `stdlib/`, and a rule written as "not under stdlib"
      # let it through.
      #
      # `nil` for the core root -- RBS not saying where it keeps its own
      # signatures -- makes every caller decline rather than guess.
      def assertable_roots
        @assertable_roots ||= begin
          core = RBS::EnvironmentLoader::DEFAULT_CORE_ROOT&.to_s
          core.nil? ? nil : [core, @workspace_root].compact
        end
      rescue StandardError
        nil
      end

      def assertable_declaration?(path)
        roots = assertable_roots
        return false if roots.nil? || path.to_s.empty?

        roots.any? { |root| path.to_s.start_with?(root) }
      end

      def load_rbi_methods(workspace_root, diagnostics)
        return {} unless workspace_root

        patterns = [
          File.join(workspace_root, "sorbet", "rbi", "**", "*.rbi"),
          File.join(workspace_root, "sig", "**", "*.rbi")
        ]
        patterns.flat_map { |pattern| Dir.glob(pattern) }.uniq.sort.each_with_object({}) do |path, methods|
          # `UriUtil.from_path`, not a concatenation: a workspace under a
          # directory named with a `#` produced a URI whose path stopped
          # at the `#` -- everything after it read as a fragment, and
          # `UriUtil.to_path` did not come back to a file that exists. The
          # converter escapes; two hand-written `"file://\#{path}"` did
          # not, and this was one of them (`024.340`).
          uri = UriUtil.from_path(path)
          result = RbiParser.parse(File.read(path, encoding: Encoding::UTF_8), uri: uri)
          diagnostics.concat(result.diagnostics)
          result.signature_methods.each do |signature|
            methods[signature.symbol_id] = signature.with(generation: @generation + 1)
          end
        rescue StandardError => e
          diagnostics << { severity: :warning, message: "failed to load RBI at #{path}: #{e.message}", location: nil }
        end
      end

      def add_project_sig(loader, workspace_root, diagnostics)
        return unless workspace_root

        sig_dir = File.join(workspace_root, "sig")
        return unless File.directory?(sig_dir)

        loader.add(path: Pathname(sig_dir))
      rescue StandardError => e
        diagnostics << { severity: :warning, message: "failed to load project sig/: #{e.message}", location: nil }
      end

      # Best-effort only: a Bundler-resolved Gem's own `sig/` directory (the
      # common convention for a gem that ships its own RBS) is added
      # directly; a Gem with no bundled RBS and no rbs_collection entry
      # simply contributes nothing, silently -- "absent rbs_collection" is
      # an explicit acceptance scenario, not an error.
      def add_gem_signatures(loader, bundle_context, diagnostics)
        return unless bundle_context

        bundle_context.each do |gem_sig_dir|
          # Read by itself first: one that does not parse is left out alone.
          RBS::EnvironmentLoader.new(core_root: nil).tap { |own| own.add(path: Pathname(gem_sig_dir)) }.load(env: RBS::Environment.new)
          loader.add(path: Pathname(gem_sig_dir))
        rescue StandardError => e
          diagnostics << { severity: :warning, message: "failed to load Gem RBS at #{gem_sig_dir}: #{e.message}",
                            location: nil }
        end
      rescue StandardError => e
        diagnostics << { severity: :warning, message: "failed to enumerate Gem RBS sources: #{e.message}",
                          location: nil }
      end

      def build_signature_method(symbol_id)
        type_name = rbs_type_name(symbol_id.owner)
        return nil unless type_name

        definition = build_definition(type_name, singleton: symbol_id.kind == :singleton_method)
        return nil unless definition

        method = definition.methods[symbol_id.name.to_sym]
        return nil unless method

        overloads = method.method_types.map { |method_type| convert_method_type(method_type) }
        return nil if overloads.empty?

        SignatureMethod.new(
          symbol_id: symbol_id,
          type_parameters: method.method_types.flat_map { |mt| mt.type_params.map(&:to_s) }.uniq,
          overloads: overloads,
          location: signature_location(method),
          source_kind: :rbs,
          generation: @generation,
          direct: method.defined_in == type_name
        )
      rescue StandardError => e
        @diagnostics << { severity: :warning, message: "failed to build signature for #{symbol_id.owner}##{symbol_id.name}: #{e.message}",
                           location: nil }
        nil
      end

      # **Keyed by the type, not by the symbol.** `#method_signatures`
      # memoises per `symbol_id`, so a *second* name on the same owner
      # missed that cache and rebuilt the owner's entire definition. The
      # undefined-method check asks about many names on one receiver by
      # construction, so that is the common case rather than the corner:
      # 40 absent names on `::String` rebuilt `::String` 40 times.
      #
      # A failed build is remembered too. It is `nil` either way to every
      # caller, and not remembering it is the same defect one layer up —
      # `#method_signatures`' `||=`, which is what `024.45` found first.
      #
      # Reset wherever `@definition_builder` is, because that is the only
      # thing that can change what a definition is.
      def build_definition(type_name, singleton:)
        key = [type_name.to_s, singleton]
        return @definition_cache[key] if @definition_cache.key?(key)

        @definition_cache[key] = build_definition_uncached(type_name, singleton: singleton)
      end

      def build_definition_uncached(type_name, singleton:)
        if singleton
          @definition_builder.build_singleton(type_name)
        else
          @definition_builder.build_instance(type_name)
        end
      rescue StandardError => e
        # **Contained** (`024.122`, extended by `024.223`): `nil` still
        # reads as "no definition", which every caller already treats as
        # cannot-say. What it did not do was leave a trace, so a class
        # whose whole definition failed to build looked exactly like one
        # RBS does not carry.
        record_signature_failure("definition of #{type_name}", e)
        nil
      end

      def convert_method_type(method_type)
        fn = method_type.type
        # `(?)` -- see TypeConverter.positional_parameter_types. Every list
        # below is absent on an UntypedFunction, so the whole shape has to
        # degrade to "nothing declared about the parameters", not to "no
        # signature at all".
        return untyped_overload(method_type, fn) unless fn.respond_to?(:required_positionals)

        Overload.new(
          required_positionals: fn.required_positionals.map { |p| TypeConverter.convert(p.type) },
          optional_positionals: fn.optional_positionals.map { |p| TypeConverter.convert(p.type) },
          # A parameter written *after* an optional one -- `(String, ?Integer, Symbol)`.
          # Dropped entirely until 0.2.0's type check needed the positional
          # order, which made the omission visible as a wrong report rather
          # than a missing one.
          trailing_positionals: fn.trailing_positionals.map { |p| TypeConverter.convert(p.type) },
          rest_positional: fn.rest_positionals && TypeConverter.convert(fn.rest_positionals.type),
          required_keywords: fn.required_keywords.transform_values { |p| TypeConverter.convert(p.type) },
          optional_keywords: fn.optional_keywords.transform_values { |p| TypeConverter.convert(p.type) },
          rest_keyword: fn.rest_keywords && TypeConverter.convert(fn.rest_keywords.type),
          block_required: !method_type.block.nil? && method_type.block.required,
          block_type: method_type.block && TypeConverter.convert_function(method_type.block.type),
          return_type: TypeConverter.convert(fn.return_type),
          # The word RBS wrote, for the label (`024.42`). Taken from the
          # RBS node rather than reconstructed from the converted type,
          # because the conversion is exactly what loses it.
          declared_return: fn.return_type.to_s,
          written_parameters: written_parameters(fn),
          written_block: method_type.block && written_block(method_type.block.type),
          type_parameters: method_type.type_params.map(&:to_s)
        )
      end

      # Each parameter as RBS writes it, its name included: `?int limit`.
      def written_parameters(function)
        parts = function.required_positionals.map(&:to_s) + function.optional_positionals.map { |param| "?#{param}" }
        parts << "*#{function.rest_positionals}" if function.rest_positionals
        parts += function.trailing_positionals.map(&:to_s)
        parts += function.required_keywords.map { |name, param| "#{name}: #{param}" }
        parts += function.optional_keywords.map { |name, param| "?#{name}: #{param}" }
        parts << "**#{function.rest_keywords}" if function.rest_keywords
        parts.map { |part| Overload.unrooted(part) }
      end

      # `|Elem| U`: what a block is given, and what it is to answer.
      def written_block(function)
        given = function.respond_to?(:required_positionals) ? written_parameters(function).join(", ") : ""
        answer = Overload.unrooted(function.return_type.to_s)
        [("|#{given}|" unless given.empty?), %w[void untyped top].include?(answer) ? "..." : answer].compact.join(" ")
      end

      # `(?)` means "takes anything", so the two *rest* slots carry that and
      # the named lists stay empty -- `OverloadResolver` reads the rest
      # slots for truthiness, so this is what makes such a method accept
      # any call rather than only a zero-argument one.
      #
      # The block is literally absent: RBS refuses to parse a block on an
      # untyped method type ("A method type with untyped method parameter
      # cannot have block"), so `method_type.block` is always nil here and
      # an expression reading it would imply a case that cannot arise.
      #
      # The return type and the type parameters are the two things a `(?)`
      # declaration still states, and both are carried through:
      # `def f: (?) -> String` really does return a String, and
      # `[U] (?) -> U` really does declare `U`. A project `sig/` reaches
      # here unnormalised, so both are pinned by fixtures.
      def untyped_overload(method_type, fn)
        Overload.new(
          required_positionals: [], optional_positionals: [], rest_positional: Types::UNKNOWN,
          required_keywords: {}, optional_keywords: {}, rest_keyword: Types::UNKNOWN,
          block_required: false, block_type: nil,
          return_type: TypeConverter.convert(fn.return_type),
          type_parameters: method_type.type_params.map(&:to_s)
        )
      end

      def signature_location(method) = location_of(method.method_types.first&.location)

      def location_of(loc)
        return nil unless loc&.buffer

        # The other hand-written one (`024.340`). This is a *go to
        # definition* target, so an unescaped `#` in the path is a
        # location the editor cannot open.
        {
          uri: UriUtil.from_path(loc.buffer.name.to_s),
          range: Index::SourceLocation.to_range(loc, loc.buffer.content.lines)
        }
      rescue StandardError
        nil
      end

      # `public_only` is asked by the completion that has a receiver in
      # front of it. A private method is exactly the one you may not call
      # that way, and RBS says which: `accessibility` is `:private` for
      # `fork`, `exec`, `abort`, `exit!`, `eval`, `initialize` and `puts`
      # on `Object`. Dropping it offered 69 of 121 labels on a plain Ruby
      # class that raise when picked (`024.99`).
      #
      # Part of the cache key, because the same type answers two
      # different questions and one of them is not a subset anybody can
      # filter down to afterwards without knowing which names were cut.
      def compute_member_names(type_name_string, singleton, public_only = false)
        type_name = rbs_type_name(type_name_string)
        return [] unless type_name

        definition = build_definition(type_name, singleton: singleton)
        # `#build_definition` already caught the failure and recorded it,
        # so the rescue below never sees one -- this early return is where
        # a failed build actually arrives, and it used to leave by the
        # same door as a type RBS does not carry.
        return unavailable_or(rbi_member_names(type_name_string, singleton), type_name) unless definition

        rbs_names = definition.methods
                              .reject { |_, method| public_only && method.accessibility == :private }
                              .reject { |_, method| reopening_of_a_core_type?(type_name, method) }
                              .keys.map(&:to_s)
        rbi_names = rbi_member_names(type_name_string, singleton)
        (rbs_names + rbi_names).uniq.sort
      rescue StandardError => e
        # **Contained** (`024.223`): the RBI half is a genuinely narrower
        # answer and is returned when it has anything to say. When it has
        # nothing, the result would be an `[]` indistinguishable from "this
        # type declares no methods" -- which is the assertion that produced
        # the false report -- so it is marked instead.
        record_signature_failure("members of #{type_name_string}", e)
        unavailable_or(rbi_member_names(type_name_string, singleton), type_name)
      end

      # **A library may introduce a namespace; it may not reopen a core
      # class** (`024.321`).
      #
      # Loading all 61 stdlib libraries brings their reopenings: `json`
      # puts `to_json` on `Object`, `pp` puts `pretty_inspect` there,
      # `shellwords` puts `shellescape` on `String`. Ruby has none of them
      # unless the program required the library --
      # `ruby -e 'class A; end; A.new.to_json'` raises NoMethodError --
      # so offering them completes a label that raises when picked, hovers
      # a signature the receiver has not got, and silences the correct
      # report that the method is absent. Three such reports vanished on a
      # plain fixture before this.
      #
      # The test is per *member*, not per type: `Date` is a library's own
      # class and keeps everything, while `Object` keeps only what core
      # declared. `#stdlib_root` answering `nil` keeps every member, which
      # is the pre-`024.321` answer and cannot invent an absence.
      def reopening_of_a_core_type?(type_name, method)
        return false unless assertable_roots
        return false unless core_declares?(type_name)

        sources = method.defs.map { |definition| definition.member.location&.buffer&.name.to_s }
        !sources.empty? && sources.none? { |path| assertable_declaration?(path) }
      rescue StandardError
        false
      end

      # Whether Ruby's own core signatures declare this type at all --
      # the question that decides whether there is a core answer to
      # prefer. Memoised per load: `#compute_member_names` asks it once
      # per member.
      def core_declares?(type_name)
        @core_declared ||= {}
        return @core_declared[type_name] if @core_declared.key?(type_name)

        @core_declared[type_name] = declaration_paths(type_name).any? { |path| assertable_declaration?(path) }
      rescue StandardError
        false
      end

      # The RBI half is a genuinely narrower answer, so it wins when it
      # has anything to say. When it has nothing, an `[]` here would be
      # indistinguishable from "this type declares no methods" -- the
      # assertion that produced `024.223`'s false report -- so a type RBS
      # does carry is marked instead.
      def unavailable_or(names, type_name)
        return names unless names.empty? && rbs_declares?(type_name)

        UNAVAILABLE
      end

      # Every caller of this already holds `@mutex` -- `#ancestors`,
      # `#member_names` and `#method_signatures` all compute inside it,
      # and Ruby's Mutex is not reentrant, so taking it here would
      # deadlock rather than protect anything.
      #
      # Deduplicated by message: a workspace with one bad `include` fails
      # once per type that reaches it, and an unbounded list of the same
      # sentence is not more information -- it is what makes a person stop
      # reading the channel that carries the one line they need.
      # Whether RBS carries a declaration for this name at all.
      #
      # `AncestorBuilder` raises the same way for "no such type" as for
      # "declared, but its ancestry cannot be built", so without this the
      # sentinel would mark every unknown type too -- the same conflation
      # `024.223` is about, pointing the other way. `class_decls` holds
      # module entries as well as class ones (probed: `::Kernel` and
      # `::Comparable` are both `true`).
      # True when at least one declaration of the type sits in a root this
      # engine may assert from -- Ruby's core, or the project's own
      # `sig/`. A class is often declared in more than one place (`json`
      # reopens `String` to add `to_json`), so this asks whether *any*
      # declaration is trusted, not whether all are.
      def assertably_declared?(qualified)
        type_name = rbs_type_name(qualified)
        return false unless type_name

        declaration_paths(type_name).any? { |path| assertable_declaration?(path) }
      rescue StandardError
        # Declining reads as "stdlib alone declares it", which keeps the
        # asserting readers where they were before `024.321`. A failure
        # here cannot widen what may be asserted, only narrow it.
        false
      end

      def primary_declaration(entry)
        entry.respond_to?(:primary_decl) ? entry.primary_decl : entry.primary.decl
      end

      # RBS 3 has `decls`, each around one, where 4 has `each_decl`.
      def declarations_of(entry)
        entry.respond_to?(:each_decl) ? entry.to_enum(:each_decl).to_a : entry.decls.map(&:decl)
      end

      # Every file a type is declared in, so provenance is asked once and
      # in one place rather than by each of the three readers that need it.
      def declaration_paths(type_name)
        entry = @rbs_environment&.class_decls&.[](type_name)
        return [] unless entry

        declarations_of(entry).map { |decl| decl.location&.buffer&.name.to_s }.reject(&:empty?)
      rescue StandardError
        []
      end

      def rbs_declares?(type_name)
        return false unless @rbs_environment && type_name

        @rbs_environment.class_decls.key?(type_name)
      rescue StandardError
        # **Contained** (`024.223`): `false` means "treat this as an
        # ordinary absence", which is the behaviour that existed before
        # the sentinel. It cannot manufacture an `UNAVAILABLE`, so a
        # failure here can only lose the new distinction, never invent it.
        false
      end

      def record_signature_failure(what, error)
        message = "failed to build #{what}: #{error.message.lines.first.to_s.strip}"
        return if @diagnostics.any? { |d| d[:message] == message }

        @diagnostics << { severity: :warning, message: message, location: nil }
      end

      def rbi_member_names(type_name_string, singleton)
        owner = Index::SymbolId.qualify_owner(type_name_string)
        kind = singleton ? :singleton_method : :instance_method
        @rbi_methods.keys.filter_map { |symbol_id| symbol_id.name if symbol_id.owner == owner && symbol_id.kind == kind }
      end

      def compute_ancestors(type_name_string)
        type_name = rbs_type_name(type_name_string)
        return [] unless type_name

        chain = @definition_builder.ancestor_builder.instance_ancestors(type_name)
        chain.ancestors.filter_map { |a| a.respond_to?(:name) ? TypeConverter.simple_name(a.name) : nil }
      rescue StandardError => e
        # **Contained** (`024.122`, corrected by `024.223`): the value is
        # `UNAVAILABLE`, which reads as an empty chain for every caller
        # that only adds reachable names, and which a caller about to
        # conclude "not declared anywhere" can tell apart from the `[]`
        # an unknown type gives. The earlier verdict here said no
        # consumer could turn the emptiness into an assertion about the
        # user's code; two could, and did.
        return [] unless rbs_declares?(type_name)

        record_signature_failure("ancestors of #{type_name_string}", e)
        UNAVAILABLE
      end

      def rbs_type_name(owner)
        return nil unless owner

        RBS::TypeName.parse(owner)
      rescue StandardError
        nil
      end
    end
  end
end
