# frozen_string_literal: true

require_relative "../features/completion_data"

module Ovallsp
  module Semantic
    # Candidates for a bare prefix -- what to offer when the user has typed
    # `art` with no receiver in front of it (0.2.0, closes 024.R8).
    #
    # The receiver-based path answers a narrow question: given this exact
    # type, what can be called on it. A bare prefix asks a much wider one,
    # and the difficulty is entirely in the answer's *size*. `a` matches
    # thousands of symbols in a real workspace, and an editor handed all of
    # them sorted alphabetically is worse than one handed none: VS Code will
    # show them, the right answer will be on page four, and the user learns
    # to stop pressing the key.
    #
    # So this class is mostly ranking and bounding, and the ordering rule is
    # a single idea -- offer what is *closest to the cursor* first:
    #
    #   locals -> methods on self, keywords -> constants -> Kernel
    #
    # and among constants, those the cursor can name as they are before
    # those of the workspace that need their namespace written, which is
    # what picking one of them inserts.
    #
    # with a hard cap and `isIncomplete` when it bites, so the editor
    # re-asks as the prefix narrows instead of filtering a truncated list
    # itself.
    class PrefixCompletion
      # Enough to fill a completion popup several times over; small enough
      # that assembling it stays cheap on the request path, which holds the
      # index lock.
      MAX_ITEMS = 50

      # One character is enough. This was 2, on the reasoning that a single
      # character matches essentially every constant and buries the two
      # sources nearer the cursor -- but the ranking already puts locals
      # and methods on self ahead of constants, the list is capped at
      # MAX_ITEMS, and the editor filters as the prefix grows.
      #
      # What the floor actually cost was the promise: the published site
      # says "Typing `A` offers candidates", which is one character and a
      # capital, and that was the one length at which a workspace class was
      # not offered. Measured on a 21.7k-symbol workspace, the floor bought
      # 0.4ms per keystroke -- 2.00ms at one character against 1.63ms at
      # two, because `prefix_search` takes only the `limit` it will return.
      MIN_PREFIX_FOR_WORKSPACE = 1

      # LSP CompletionItemKind.
      KIND_METHOD = 2
      KIND_FUNCTION = 3
      KIND_VARIABLE = 6
      KIND_CLASS = 7
      KIND_MODULE = 9
      KIND_KEYWORD = 14
      KIND_CONSTANT = 21
      CONSTANT_ICONS = { class: KIND_CLASS, module: KIND_MODULE, constant: KIND_CONSTANT }.freeze

      # The kinds that mean "something you can call here". Two sources
      # answer with them and label the same method differently, so the
      # de-duplication above has to see past that.
      CALLABLE_KINDS = [KIND_METHOD, KIND_FUNCTION].freeze

      # Lower sorts first. `sortText` is what the editor actually orders by
      # -- it will re-sort the array otherwise -- so the group index is
      # rendered into it rather than left implicit in the array order.
      GROUP_LOCAL = 0
      GROUP_SELF_METHOD = 1
      # Route helpers are assembled by `Server` rather than here, because
      # they come from the Runtime Agent rather than from the index -- but
      # they are merged into this list, so they need a band from the same
      # scale. Without one an item sorts by its label, and every band
      # prefix (`0-`..`3-`) sorts before a letter, which put route helpers
      # below everything. They are methods callable on self.
      GROUP_ROUTE_HELPER = GROUP_SELF_METHOD
      GROUP_CONSTANT = 2
      GROUP_KERNEL = 3

      Result = Data.define(:items, :incomplete)

      def initialize(query_service:, workspace_index:, constant_names: nil)
        @query_service = query_service
        @constant_names = constant_names
        @workspace_index = workspace_index
      end

      # `prefix` is what the user has typed so far, with no receiver in
      # front of it. An empty one is answered with what the surrounding
      # code itself names, not with the workspace: there is no signal in it.
      # `inherited` names the variables the class's ancestors assign.
      def items(document:, position:, prefix:, nesting: [], initial_env: {}, inherited: [])
        # `initial_env` is the ERB view seed -- the controller's ivars,
        # which the template's own body does not assign. Every `type_at`
        # caller passes it, and this one could not: `scope_at` had no
        # parameter for it, so `@` in a view offered nothing while
        # hovering the same name answered its type.
        scope = @query_service.likely_scope_at(document, position, initial_env: initial_env)
        candidates = locals(scope, prefix) + ivars(scope, inherited, prefix) + self_methods(scope, prefix)
        candidates += keywords(prefix) if prefix.length >= MIN_PREFIX_FOR_WORKSPACE
        candidates += constants(prefix, nesting) + kernel_methods(prefix) if prefix.length >= MIN_PREFIX_FOR_WORKSPACE

        # One line per name *per kind*. A name can be in more than one
        # source -- `local_variables` is Kernel's and is also callable on
        # self, and the self-methods source began offering it once
        # `members_of` learned to walk the ancestor chain for signatures.
        # Those two are the same method and printing it twice is a bug.
        #
        # Not keyed on the raw kind, because the two callable sources
        # spell it differently -- self's members are `Method` and Kernel's
        # are `Function` -- and `local_variables` reached the wire twice,
        # once with each icon. Keyed on *callable or not*: a local and a
        # method that share a name are genuinely two offers (`target =
        # Article.new` beside a `def target`), and deduplicating on the
        # label alone silently dropped the second.
        #
        # Sorted first, so the copy that survives is the nearest group's.
        ranked = candidates.sort_by { |item| [item[:__group], item[:label]] }
                           .uniq { |item| [item[:label], CALLABLE_KINDS.include?(item[:kind])] }
        # Incomplete when the cap bites. The second reason this used to
        # carry -- that below MIN_PREFIX_FOR_WORKSPACE the answer *grows a
        # new source* at the next keystroke, which client-side filtering
        # cannot produce -- is gone with the floor itself: every source
        # now answers from the first character, so a complete list stays
        # complete as the editor filters it.
        # `prefix.length < MIN_PREFIX_FOR_WORKSPACE` was the second clause
        # here and is unreachable with the floor at one: an empty prefix
        # already returned above. Removed rather than left as a condition
        # nothing can satisfy.
        Result.new(items: ranked.first(MAX_ITEMS).map { |item| finalize(item) }, incomplete: ranked.size > MAX_ITEMS)
      end

      private

      # `sortText` carries the group so the editor preserves this order;
      # `__group` is internal bookkeeping and must not reach the wire.
      # The band format, so a caller assembling items elsewhere can put
      # them on the same scale rather than guessing the string.
      def self.sort_text(group, label)
        format("%<group>d-%<label>s", group: group, label: label)
      end

      def finalize(item)
        group = item.fetch(:__group)
        item.except(:__group).merge(sortText: PrefixCompletion.sort_text(group, item[:label]))
      end

      def matches?(name, prefix)
        name.to_s.downcase.start_with?(prefix.downcase)
      end

      def locals(scope, prefix)
        scope.locals.filter_map do |name, type|
          next unless matches?(name, prefix)

          { label: name, kind: KIND_VARIABLE, detail: Types.display(type), __group: GROUP_LOCAL }
        end
      end

      # 024.86, and the roadmap's "completion of `@ivar` names the
      # moment you type the sigil". The names come from the whole
      # class, not only the method being edited -- an ivar assigned in
      # `setup` and read in `use` is the shape this is for.
      def ivars(scope, inherited, prefix)
        inherited.to_h { |name| [name, Types::UNKNOWN] }.merge(scope.ivars).filter_map do |name, type|
          next unless matches?(name, prefix)

          { label: name, kind: KIND_VARIABLE, detail: Types.display(type), __group: GROUP_LOCAL }
        end
      end

      # The same `members_of` the receiver path calls, with the receiver
      # taken from lexical scope instead of from before a dot.
      #
      # The nil guard is about *cost*, not correctness: `members_of`
      # already answers empty for a nil receiver, so removing it changes
      # no result -- it changes how much work every keystroke at a file's
      # top level does, on the request path, holding the index lock.
      # Pinned as such, by asserting the call is not made.
      def self_methods(scope, prefix)
        return [] unless scope.self_type

        members = @query_service.members_of(scope.self_type, prefix: prefix)
        members = members.select { |member| member.origin == :source } if prefix.empty?
        members.map do |member|
          { label: member.name, kind: KIND_METHOD, detail: member.detail && Types.display(member.detail),
            data: Features::CompletionData.of_method(scope.self_type, member.name), __group: GROUP_SELF_METHOD }
        end
      end

      # `WorkspaceIndex#prefix_search`, not `#search`. `search` answers
      # `workspace/symbol`'s question -- substring, every kind -- and
      # narrowing its answer afterwards narrows what survived *its*
      # truncation: on a workspace with more than `limit` substring
      # matches the prefix matches can all have been dropped already, and
      # this group came back empty. `search` also returns methods, which
      # were being offered here as `CompletionItemKind.Class` under a
      # group documented as constants.
      CONSTANT_KINDS = %i[class module constant].freeze

      KEYWORDS = %w[
        BEGIN END alias and begin break case class def defined? do else elsif end ensure false for if in module next
        nil not or redo rescue retry return self super then true undef unless until when while yield
        __FILE__ __LINE__ __method__ __dir__
      ].freeze

      def keywords(prefix)
        KEYWORDS.select { |word| word.start_with?(prefix) }
                .map { |word| { label: word, kind: KIND_KEYWORD, __group: GROUP_SELF_METHOD } }
      end

      def constants(prefix, nesting)
        return [] if prefix.start_with?("@")

        seen = visible_constants(prefix, nesting)
        @workspace_index.prefix_search(prefix, limit: MAX_ITEMS * 4, kinds: CONSTANT_KINDS).each do |symbol_id|
          name = symbol_id.name.to_s.split("::").last
          path = Index::SymbolId.bare_name([symbol_id.kind == :constant ? symbol_id.owner : nil, symbol_id.name].compact.join("::"))
          seen[name] ||= { label: name, kind: CONSTANT_ICONS.fetch(symbol_id.kind), detail: symbol_id.name.to_s,
                           insertText: path, data: { constant: path }, __group: GROUP_CONSTANT }
        end
        seen.values
      end

      def visible_constants(prefix, nesting)
        return {} unless @constant_names

        @constant_names.visible(prefix, nesting: nesting).to_h do |entry|
          [entry.name, PrefixCompletion.constant_item(entry).merge(__group: GROUP_CONSTANT)]
        end
      end

      def self.constant_item(entry)
        { label: entry.name, kind: CONSTANT_ICONS.fetch(entry.kind), detail: "::#{entry.path}", data: { constant: entry.path } }
      end

      # So `pu` offers `puts`. Kernel is what a receiverless call falls
      # back to in Ruby, which makes it the last honest source rather than
      # an arbitrary one.
      def kernel_methods(prefix)
        kernel = Types.core("Kernel")
        @query_service.members_of(kernel, prefix: prefix).map do |member|
          { label: member.name, kind: KIND_FUNCTION, detail: member.detail&.to_s,
            data: Features::CompletionData.of_method(kernel, member.name), __group: GROUP_KERNEL }
        end
      end
    end
  end
end
