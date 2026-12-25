# frozen_string_literal: true

require_relative "finding"
require_relative "configuration"
require_relative "call_checker"
require_relative "constant_lookup"
require_relative "semantic_context"
require_relative "../parser_service"
require_relative "../semantic/reference_resolver"
require_relative "../types"
require_relative "../index/symbol_id"

module Ovallsp
  module Diagnostics
    # Reports only high-confidence errors, by design -- "Core policy:
    # 誤検出率を最優先する" (false-positive rate is the top priority,
    # above catching everything) (docs/design/tasks/015-confidence-aware-diagnostics.md).
    #
    # What the calls in a document get wrong is `CallChecker`'s to say.
    # The rest -- constants, route helpers, instance variables a view reads
    # and nothing assigns -- is here.
    class Engine
      MODES = Configuration::MODES
      MODE_RANK = { safe: 0, standard: 1, strict: 2 }.freeze
      ROUTE_HELPER_PATTERN = /\A(?<base>.+)_(?:path|url)\z/

      def analyze(document:, semantic_context:, mode: :safe, severities: {}, budget: nil,
                  configuration: Configuration.new(mode: mode, severities: severities))
        summary = ParserService.new.summarize(document)
        # Everything below asks the type engine about positions in
        # `summary`'s coordinates, and for an .erb file those are the
        # *extracted* Ruby regions -- ParserService extracts before
        # parsing. Passing the raw template on meant every receiver in a
        # template was resolved against HTML, so a partial's local read as
        # a String and its own methods were reported missing. Extraction
        # preserves line and column layout, so no range needs remapping.
        document = analysis_document(document)
        root = semantic_context.local_inferencer.analysis_of(document).root
        resolver = build_resolver(semantic_context)
        resolved = resolver.resolve(document, summary.reference_candidates, uri: document.uri,
                                                                             generation: semantic_context.generation)
        resolved_locations = resolved.each_with_object({}) { |r, h| h[r.location] = true }

        findings = syntax_findings(summary, semantic_context.generation)
        # A file that does not parse gets its syntax errors and nothing
        # else. Prism is error-tolerant, so there is still a tree -- one
        # error recovery invented parts of, and every semantic answer
        # below is computed from it. Typing a `.` at the end of a method
        # made `a.end` a call, and the engine reported that the class has
        # no method named `end`, on the commonest editing action there is.
        #
        # Gated here rather than in each check, so a check added later
        # cannot assert about a node nobody wrote.
        return configuration.apply(findings, budget: budget) unless findings.empty?

        guards = names_guarded_by_respond_to(root)
        calls = guards.nil? ? [] : call_findings(document, summary, semantic_context, guards, configuration)
        helpers = unknown_route_helper_findings(summary, resolved_locations, semantic_context)
        # `posts_pth` names a route more precisely than it names a method.
        named = helpers.to_set(&:range)
        findings.concat(calls.reject { |finding| named.include?(finding.range) }, helpers)
        findings.concat(unresolved_constant_findings(root, summary, semantic_context, configuration.mode))
        findings.concat(unassigned_ivar_findings(root, summary, semantic_context))

        configuration.apply(findings, budget: budget)
      end

      private

      def analysis_document(document)
        return document unless document.uri.to_s.end_with?(".erb")

        TextDocument.new(
          uri: document.uri, text: Erb::RubyRegionExtractor.extract_ruby_source(document.text),
          version: document.version, language_id: "ruby"
        )
      end

      def build_resolver(context)
        Semantic::ReferenceResolver.new(
          workspace_index: context.workspace_index, method_resolver: context.method_resolver,
          local_inferencer: context.local_inferencer, model_registry: context.model_registry,
          route_registry: context.route_registry
        )
      end

      def call_findings(document, summary, context, guards, configuration)
        CallChecker.new(
          document: document, context: context, analysis: context.local_inferencer.analysis_of(document, context.given),
          macros: summary.macro_call_ranges, guarded: ->(name, line) { guarded_here?(guards, name, line) },
          strict: configuration.nil_checked?
        ).findings
      end

      def syntax_findings(summary, generation)
        summary.diagnostics.map do |d|
          Finding.new(code: "syntax-error", message: d[:message], range: d[:range], severity: :error,
                      confidence: :high, generation: generation)
        end
      end

      # Reports a read of an instance variable that nothing assigns
      # (0.2.0, closes 024.R6).
      #
      # Ruby answers `nil` for an unassigned ivar rather than raising, so
      # `@usr` where the code meant `@user` is a mistake the language
      # never surfaces -- the view renders empty and nobody is told why.
      #
      # Runs only where a caller has worked out what this document is
      # actually given: `assigned_ivars` nil means no such context exists,
      # and reporting every `@ivar` in a file nobody established a context
      # for is exactly the wrong report. An *empty* set is a real answer
      # (an action that assigns nothing) and is checked.
      def unassigned_ivar_findings(root, summary, context)
        assigned = context.assigned_ivars
        return [] unless assigned

        # A name the document assigns itself is assigned, whatever its
        # caller does or does not hand it.
        local = ivar_writes(root)

        return [] if local.nil?

        # `defined?(@x)` tests for existence rather than reading a value,
        # and it is the idiom written specifically to be safe about an
        # ivar that may not be there. By name rather than by location: a
        # file defensive about a name is defensive about it, and the typo
        # this check exists for appears in no `defined?`.
        # A failure here would leave `tested` empty, which reads as "this
        # file is defensive about nothing" and turns every `defined?(@x)`
        # into a report. Enumerating is what decides whether to assert,
        # so a failure to enumerate has to decline (`024.122`).
        tested = ivar_names_tested_for_existence(root)
        return [] if tested.nil?

        summary.reference_candidates.filter_map do |candidate|
          next unless candidate.kind == :ivar
          next if local.include?(candidate.name)
          next if tested.include?(candidate.name)
          next if assigned.include?(candidate.name)

          Finding.new(
            code: "unassigned-ivar",
            message: "`#{candidate.name}` is never assigned before this is read",
            range: candidate.location, severity: :warning, confidence: :high,
            evidence: { ivar: candidate.name }, generation: context.generation
          )
        end
      end

      # Every ivar named inside a `defined?`, in one parse of the document.
      # Nil, not `[]`, when it cannot look: see the caller. `[]` is the
      # answer for a file that tests nothing, and the two must not be the
      # same value.
      def ivar_names_tested_for_existence(root)
        collector = DefinedIvarCollector.new
        root.accept(collector)
        collector.names
      rescue StandardError
        nil
      end

      # Every name a *receiverless* `respond_to?` names with a literal
      # symbol or string, in one parse of the document.
      #
      # **Receiverless**, because `other.respond_to?(:x)` is a statement
      # about `other` and says nothing about what `self` answers to.
      # **Literal**, because a computed name is exactly what cannot be
      # read, and a guard this cannot read must not be treated as one.
      #
      # `nil` on any failure, which every caller turns into "do not
      # assert": enumerating is what decides whether to speak, so a
      # failure to enumerate has to decline (`024.122`).
      def names_guarded_by_respond_to(root)
        collector = RespondToGuardCollector.new
        root.accept(collector)
        collector.guards
      rescue StandardError
        nil
      end

      # **A guard says something about `self`, on the side of the condition
      # that runs when it is true.**
      #
      # Two versions preceded this. The first collected bare names and the
      # check read them file-wide, which said that a guard in one method
      # covers an unguarded call in another and that a guard on `self`
      # covers `Other.new.maybe_there`. The second scoped a guard to the
      # body it was written in and *documented* that it did not model the
      # branch -- and a follow-up review's verdict was that documenting
      # the gap does not satisfy the condition. It does not: a guard in
      # the false arm exempted the true arm, and Ruby raises there.
      #
      #   $ ruby -e '
      #   class W
      #     def guarded_true;  if respond_to?(:maybe) then maybe else 0 end; end
      #     def guarded_false; if respond_to?(:maybe) then 0 else maybe end; end
      #     def early;         return 1 unless respond_to?(:maybe); maybe; end
      #     def andform;       respond_to?(:maybe) && maybe; end
      #   end
      #   %i[guarded_true guarded_false early andform].each do |m|
      #     begin
      #       W.new.send(m); puts "#{m}: ran"
      #     rescue NameError => e
      #       puts "#{m}: NameError"
      #     end
      #   end'
      #   # => guarded_true: ran
      #   #    guarded_false: NameError
      #   #    early: ran
      #   #    andform: ran
      #   # ruby 3.4.10
      #
      # So the scope is the *consequent*, in four shapes:
      #
      # - `if` (block and modifier alike, which Prism gives as one node):
      #   the statements. Its `subsequent` is not guarded.
      # - `unless`: the `else_clause` -- **and**, when its statements
      #   cannot fall through (`return`, `raise`, `next`, `break`,
      #   `throw`), everything after it in the enclosing body. That is
      #   `return unless respond_to?(:x)`, the commonest spelling in Ruby
      #   and the one a rule that only reads the arms would lose.
      # - `and`: the right operand.
      # - `or` whose right cannot fall through: everything after it.
      #
      # A `respond_to?` that is not a condition at all guards nothing,
      # which is the one case the body-scoped version got backwards.
      #
      # Line ranges rather than node identity, because the check compares
      # against a `ReferenceCandidate`'s location and has no node.
      class RespondToGuardCollector < Prism::Visitor
        Guard = Struct.new(:name, :first_line, :last_line)

        # A statements node that cannot fall through to what follows it.
        # `return` and `raise` are the two this idiom is written with;
        # `next` and `break` are the same claim inside a block.
        LEAVES = [Prism::ReturnNode, Prism::NextNode, Prism::BreakNode].freeze

        attr_reader :guards

        def initialize
          @guards = []
          @bodies = []
          super
        end

        def visit_def_node(node) = within(node) { super }
        def visit_class_node(node) = within(node) { super }
        def visit_module_node(node) = within(node) { super }
        def visit_singleton_class_node(node) = within(node) { super }

        def visit_if_node(node)
          record(node.predicate, node.statements)
          super
        end

        def visit_unless_node(node)
          record(node.predicate, node.else_clause)
          record(node.predicate, rest_of_body_after(node)) if leaves?(node.statements)
          super
        end

        def visit_and_node(node)
          record(node.left, node.right)
          super
        end

        def visit_or_node(node)
          record(node.left, rest_of_body_after(node)) if leaves?(node.right)
          super
        end

        private

        # `nil` and `self` alike, which is what the parser's own
        # `#open_surface_kind` already does. Reading only `nil` left the
        # explicit spelling -- ordinary in application code -- reported.
        def about_self?(node) = node.receiver.nil? || node.receiver.is_a?(Prism::SelfNode)

        def within(node)
          @bodies.push(node)
          yield
        ensure
          @bodies.pop
        end

        # Every literal name a receiverless `respond_to?` inside
        # `condition` tests. Inside rather than "is": `a && respond_to?(:x)`
        # and `respond_to?(:x) && b` both make the consequent conditional
        # on it.
        def guarded_names(condition)
          return [] unless condition

          names = []
          walk(condition) do |node|
            next unless node.is_a?(Prism::CallNode) && node.name == :respond_to? && about_self?(node)

            Array(node.arguments&.arguments).each do |argument|
              names << argument.unescaped.to_s if argument.is_a?(Prism::SymbolNode) || argument.is_a?(Prism::StringNode)
            end
          end
          names
        end

        def record(condition, consequent)
          return unless consequent

          names = guarded_names(condition)
          return if names.empty?

          names.each do |name|
            @guards << Guard.new(name, consequent.location.start_line, consequent.location.end_line)
          end
        end

        # Whether `node` transfers control rather than falling through, so
        # that reaching the line after it means the condition was true.
        # A `raise` is a call, not a node type, which is why it is named.
        def leaves?(node)
          return false unless node

          statements = node.is_a?(Prism::StatementsNode) ? node.body : [node]
          last = statements.last
          return false unless last
          return true if LEAVES.any? { |kind| last.is_a?(kind) }

          last.is_a?(Prism::CallNode) && last.receiver.nil? && %i[raise throw fail exit abort].include?(last.name)
        end

        # From just after `node` to the end of the body it is written in.
        # A struct with the two line numbers rather than a Prism node,
        # because there is no node for "the rest of this body".
        def rest_of_body_after(node)
          body = @bodies.last
          return nil unless body

          last_line = body.location.end_line
          return nil if node.location.end_line >= last_line

          Range.new(node.location.end_line + 1, last_line).then do |lines|
            Struct.new(:location).new(Struct.new(:start_line, :end_line).new(lines.first, lines.last))
          end
        end

        def walk(root, &block)
          block.call(root)
          root.compact_child_nodes.each { |child| walk(child, &block) }
        end
      end

      class DefinedIvarCollector < Prism::Visitor
        attr_reader :names

        def initialize
          @names = []
          super
        end

        def visit_defined_node(node)
          node.value&.accept(NameOfIvarRead.new(@names))
          super
        end
      end

      class NameOfIvarRead < Prism::Visitor
        def initialize(sink)
          @sink = sink
          super()
        end

        def visit_instance_variable_read_node(node)
          @sink << node.name.to_s
          super
        end
      end

      # The parser records a read and a write as the same `:ivar` candidate
      # kind -- rename and references both want them together -- so the
      # writes are recovered here instead. This is what makes
      # `<% @total = 1 %><%= @total %>` in a view not a mistake.
      def ivar_writes(root)
        collector = IvarWriteCollector.new
        root.accept(collector)
        collector.names
      rescue StandardError
        nil
      end

      # Every form of `@x = ...`: plain, `||=`/`&&=`, `+=` and friends,
      # and a block/rescue target. Missing one reports a variable the file
      # visibly assigns two lines up.
      class IvarWriteCollector < Prism::Visitor
        attr_reader :names

        def initialize
          @names = []
          super
        end

        %i[instance_variable_write_node instance_variable_or_write_node
           instance_variable_and_write_node instance_variable_operator_write_node
           instance_variable_target_node].each do |suffix|
          define_method(:"visit_#{suffix}") do |node|
            @names << node.name.to_s
            super(node)
          end
        end
      end

      # Reports a positional argument whose own inferred type cannot be
      # the type the signature declares for that parameter (0.2.0, closes
      # 024.R2).
      #
      # Held to the same standard as the count check above: a wrong
      # "expected Integer, got String" on code that runs is worse than no
      # type checking at all. So this reports only where every input is
      # stated rather than inferred:
      #
      # - the expected type comes from RBS/RBI, not from guessing at what
      #   a Ruby parameter is "used like" -- Ruby source declares no
      #   parameter types, and inferring them is a different project;
      # - the signature has exactly one overload, because an argument that
      #   cannot match one overload may be exactly right for another, and
      #   choosing between them is the guessing this refuses to do;
      # - the declared type is a plain class, not a union or an interface:
      #   "cannot be any member of this union" is a question this narrow
      #   version does not answer;
      # - the argument's own type is a plain class too, and is not that
      #   class or any of its descendants.
      #
      # Everything else stays silent.
      # Converted RBS names that look like Ruby constants and are not.
      NOT_A_RUBY_CLASS = %w[Boolean].freeze

      # A subclass is a perfectly good instance of its parent, and
      # reporting one is the false positive this check most has to avoid:
      # it fires on correct, idiomatic code.
      #
      # The two ancestry sources have to be *joined*, not asked in
      # parallel. A real chain crosses the boundary -- `MyError <
      # StandardError` is in the workspace index and `StandardError <
      # Exception` is only in RBS -- so neither source alone contains the
      # pair, and asking both about the same class answers "no" for a
      # relation that plainly holds. The workspace chain is walked first,
      # then RBS is asked about every name it reached.
      #
      # The `expected` side is compared bare; the reachable side is not
      # normalised at all. `HierarchyIndex` returns a workspace-resolved
      # entry `::`-prefixed and an external one without -- but the
      # expected type is necessarily RBS-declared, so the signature
      # environment returns a bare name for it whichever way the workspace
      # spelled it. `ancestor_names` below says why normalising there is
      # a transformation no input reaches.
      # Ruby's numeric tower is not its class hierarchy. `Integer` does
      # not inherit `Float`, but `zoom(2)` where a Float is declared is
      # ordinary working code: Ruby coerces, and every arithmetic
      # operation such a method can perform accepts both. `Numeric` needs
      # no entry -- `Integer < Numeric` is a real ancestry. The other
      # direction stays reported, because a Float where an Integer is
      # declared is what an array index or `String#*` actually breaks on.
      COERCES_TO = { "Integer" => %w[Float Complex Rational] }.freeze

      # A name a Ruby method can have *and* a reader would call an
      # identifier. Anything else -- `<=>`, `==`, `..`, `!`, `[]`, `<<`,
      # `+` -- is an operator, and the node at the argument's end offset
      # is then its right operand rather than the argument.
      IDENTIFIER_METHOD_NAME = /\A[A-Za-z_]\w*[?!]?\z/

      # Node types that are a composition rather than a value: their end
      # offset belongs to a sub-expression whose type is not the
      # argument's.
      COMPOSED_ARGUMENT_NODES = [Prism::RangeNode, Prism::AndNode, Prism::OrNode,
                                 Prism::IfNode, Prism::UnlessNode].freeze

      # Every Ruby object has these, whatever the index knows about it.
      # `HierarchyIndex` appends the implicit tail only for a name it has
      # a *class declaration* for, so a class made by `Data.define` or
      # `Struct.new` -- indexed as a constant -- reached nothing but its
      # own name and was reported incompatible with `Object`.
      UNIVERSAL_ANCESTORS = %w[Object Kernel BasicObject].freeze

      # By default only where every gem the workspace names was read: a
      # constant one of them defines is not a missing one. `standard` asks
      # whatever is known.
      def unresolved_constant_findings(root, summary, context, mode)
        certain = context.method_resolver.library_state == :complete
        return [] unless certain || MODE_RANK.fetch(mode) >= MODE_RANK.fetch(:standard)

        lookup = ConstantLookup.new(context)
        excused = ConstantsAskedAbout.in(root)
        summary.reference_candidates.filter_map do |candidate|
          next unless candidate.kind == :constant
          next if lookup.found?(candidate.name.to_s, nesting: candidate.lexical_nesting)
          next if excused.include?(candidate.name.to_s.split("::").first(candidate.name.to_s.start_with?("::") ? 2 : 1).last)
          next if mode == :safe && !missing_from_a_closed_place?(candidate, context)
          # Until everything has been read, a class of that name somewhere
          # else is reason enough not to say.
          next if !certain && context.workspace_index.resolve_type_name(candidate.name)

          Finding.new(
            code: "unresolved-constant", message: "cannot resolve constant `#{candidate.name}`",
            range: candidate.location, severity: :warning, confidence: :low,
            evidence: { name: candidate.name }, generation: context.generation
          )
        end
      end

      # `Foo` alone names nothing anywhere. `Foo::Bar` is missing where
      # `Foo` is a namespace of the workspace's own, written out in full: a
      # gem's may be filled in by an extension or by `autoload`.
      def missing_from_a_closed_place?(candidate, context)
        parent = candidate.name.to_s.delete_prefix("::")[/\A(.+)::/, 1]
        return true if parent.nil?

        index = context.workspace_index
        nesting = Array(candidate.lexical_nesting)
        owner = index.nested_type_name(parent, nesting: nesting) || index.resolve_type_name("::#{parent}")
        return false unless owner && index.class_declarations(owner).none? { |place| index.library?(place[:uri]) }

        !index.open_surface?(owner, singleton: true) && !context.signatures&.declares?(owner)
      end

      # Constants a file tests for before using, or recovers from the
      # absence of.
      class ConstantsAskedAbout < Prism::Visitor
        def self.in(root) = new.tap { |visitor| root.accept(visitor) }

        # `require "dalli"` under a `rescue LoadError` asks about `Dalli`.
        def include?(name) = @names.include?(name) || @libraries.include?(name.downcase)

        def initialize
          super
          @names = Set.new
          @libraries = Set.new
          @asking = false
        end

        def visit_constant_read_node(node)
          @names << node.name.to_s if @asking
        end

        def visit_constant_path_node(node)
          @names << node.name.to_s if @asking && node.parent.nil?
          super
        end

        def visit_defined_node(node) = asking { super }

        def visit_begin_node(node)
          rescued = node.rescue_clause && node.slice.match?(/rescue\s+(?:.*\b)?(?:NameError|LoadError)\b/)
          rescued ? asking { super } : super
        end

        def visit_rescue_modifier_node(node) = asking { super }

        def visit_call_node(node)
          argument = node.arguments&.arguments&.first
          if @asking && %i[require gem].include?(node.name) && argument.is_a?(Prism::StringNode)
            @libraries << argument.unescaped.split("/").first.delete("_-").downcase
          end
          if %i[const_defined? const_set const_get autoload].include?(node.name) && argument.respond_to?(:unescaped)
            @names << argument.unescaped.split("::").first
          end
          super
        end

        private

        def asking
          before = @asking
          @asking = true
          yield
        ensure
          @asking = before
        end
      end
      private_constant :ConstantsAskedAbout

      # Whether a `respond_to?` asked of `self` covers a call to `name` on
      # this line.
      def guarded_here?(guards, name, line)
        guards.any? { |guard| guard.name == name && (guard.first_line..guard.last_line).cover?(line + 1) }
      end

      def unknown_route_helper_findings(summary, resolved_locations, context)
        return [] unless context.route_registry
        # `Server` always constructs a registry, so its presence says
        # nothing; whether a snapshot ever reached it is the question
        # (024.24).
        return [] unless context.route_registry.loaded?

        summary.reference_candidates.filter_map do |candidate|
          next unless candidate.kind == :method_call && candidate.receiver.nil?
          next if resolved_locations[candidate.location]

          match = ROUTE_HELPER_PATTERN.match(candidate.name)
          next unless match
          next if context.route_registry.helper(match[:base])

          Finding.new(
            code: "unknown-route-helper", message: "no route named `#{match[:base]}` (`#{candidate.name}` is unresolved)",
            range: candidate.location, severity: :warning, confidence: :high,
            evidence: { helper: candidate.name }, generation: context.generation
          )
        end
      end

    end
  end
end
