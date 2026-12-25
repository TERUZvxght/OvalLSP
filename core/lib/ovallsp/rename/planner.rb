# frozen_string_literal: true

require_relative "plan"
require_relative "names"
require_relative "relations"
require_relative "family"
require_relative "conflicts"
require_relative "../interpreter"

module Ovallsp
  module Rename
    # Turns the symbol under the cursor into the edits that rename it, or
    # into the reason there are none. Whatever is renamed is renamed whole:
    # `Family` says what goes together, and where part of it cannot be
    # edited nothing is.
    #
    # The edits are where the index has a declaration and where the
    # reference index is certain. Calls of that name on something whose
    # type is not known are not edited and are listed, so that whoever asked
    # can be told.
    class Planner
      FROM_RAILS = { route_helper: "the route", active_record_column: "the column",
                     active_record_association: "the association" }.freeze
      METHODS = %i[instance_method singleton_method].freeze

      # Macros whose argument is the name of the one thing they make.
      EXACT = %i[scope].freeze

      # Ruby calls these by name, on an object or on a class, and Enumerable
      # calls `each`.
      HOOKS = %w[initialize initialize_copy initialize_dup initialize_clone method_missing respond_to_missing? inherited
                 included extended prepended method_added singleton_method_added method_removed const_missing
                 marshal_dump marshal_load _dump _load to_str to_ary to_hash to_proc to_path to_io to_int coerce exception
                 deconstruct deconstruct_keys].freeze

      def initialize(workspace_index:, reference_index:, hierarchy_index: nil)
        @workspace_index = workspace_index
        @reference_index = reference_index
        relations = Relations.new(hierarchy_index)
        @relations = relations
        @family = Family.new(index: workspace_index, references: reference_index, relations: relations)
        @conflicts = Conflicts.new(index: workspace_index, references: reference_index, relations: relations)
      end

      # What the editor starts its box with, or nil where nothing is to be
      # renamed.
      def prepare(symbol_id)
        return nil if symbol_id.nil? || symbol_refusal(symbol_id) || locations_for(symbol_id).empty?

        { placeholder: placeholder(symbol_id) }
      end

      # What a keyword parameter is besides `symbol_id`, itself included.
      def parameter(symbol_id) = @family.parameter(symbol_id)

      # Why this is not renamed whatever the new name, or nil. `prepare` and
      # `plan` both ask, so that no box opens for a rename that is refused.
      def symbol_refusal(symbol_id)
        family = @family.of(symbol_id)
        family.lazy.filter_map { |member| refusal_of(member) }.first
      end

      def plan(symbol_id, new_name:, generation:)
        return Plan.new(target: nil, generation: generation) unless symbol_id
        return Plan.new(target: symbol_id, generation: generation) if new_name == placeholder(symbol_id)

        family = @family.of(symbol_id)
        reason = family.lazy.filter_map { |member| refusal_of(member) }.first
        return refused_plan(symbol_id, generation, reason) if reason

        renamed = family.to_h { |member| [member, renamed(member, word_of(new_name, symbol_id))] }
        wrong = renamed.find { |member, name| !Names.valid?(member.kind, name) && !writer?(member, name) }
        return refused_plan(symbol_id, generation, not_a_name(wrong)) if wrong

        conflicts = renamed.flat_map { |member, name| @conflicts.of(member, name) }.uniq
        return conflicted_plan(symbol_id, conflicts, generation) unless conflicts.empty?

        edits = renamed.flat_map { |member, name| edits_for(member, name) }.group_by { |edit| edit.values_at(:uri, :range) }
                       .map { |_, same| same.map { |edit| edit[:new_text] }.uniq.one? ? same.first : both_sides(same.first, renamed[symbol_id]) }
        Plan.new(target: symbol_id, confirmed_edits: edits, dynamic_candidates: untouched(family, edits), generation: generation)
      end

      private

      # --- what cannot be renamed ---------------------------------------

      def refusal_of(member)
        name = simple_name(member)
        source = FROM_RAILS[member.kind]
        return "`#{name}` comes from #{source}. Rename it there." if source

        declarations = @workspace_index.declarations_with_uri(member)
        return "`#{name}` is declared by an installed gem." if declarations.any? { |uri, _| @workspace_index.library?(uri) } || gems_keyword?(member)
        return "`#{name}` is bound by a pattern or a block's keyword parameter, where the name means more than the variable." if binding_site_unknown?(member)
        return "`#{name}` is assigned somewhere this cannot see." if assigned_elsewhere?(member)
        return nil unless METHODS.include?(member.kind)
        return "`#{name}` is not a name that can be changed." unless Names::METHOD.match?(name)
        return "Ruby calls `#{name}` by its name." if called_by_ruby?(member)

        macro = @family.macros(member).find { |found| !Family::ATTRIBUTES.key?(found) && !EXACT.include?(found) }
        macro && "`#{name}` is made by `#{macro}`, which reads more than the name from its argument. Change it there."
      end

      def called_by_ruby?(member)
        return true if HOOKS.include?(member.name)

        singleton = member.kind == :singleton_method
        chain = @relations.inherited_owners(member.owner).map { |owner| Index::SymbolId.bare_name(owner) }
        return Interpreter.method?("Class", member.name, singleton: false, public_only: true) if singleton

        return true if member.name == "each" && chain.include?("Enumerable")

        (chain | ["Object"]).any? { |owner| Interpreter.method?(owner, member.name, singleton: false, public_only: true) }
      end

      def gems_keyword?(member) = member.kind == :keyword && @family.library_keyword?(member)

      # A local whose occurrences hold no write is bound by something this
      # does not record: a block's keyword parameter, or `in {name:}`. Rewriting the
      # rest would leave the binding behind.
      def binding_site_unknown?(symbol_id)
        return false unless %i[local_variable keyword].include?(symbol_id.kind)
        return true if @workspace_index.pattern_bound_name?(simple_name(symbol_id))

        references = @reference_index.references(symbol_id, minimum_confidence: :high)
        references.any? && references.none?(&:write)
      end

      # In a template no controller is known for, or a script.
      def assigned_elsewhere?(member)
        member.kind == :ivar && member.owner.nil? && @reference_index.references(member).none?(&:write)
      end

      # --- names ----------------------------------------------------------

      def simple_name(symbol_id) = symbol_id.name.to_s.split("::").last

      def placeholder(symbol_id)
        name = simple_name(symbol_id)
        METHODS.include?(symbol_id.kind) && name.match?(/\w=\z/) ? name.delete_suffix("=") : name
      end

      # The new name without what its kind adds: `@total`, `total=`.
      def word_of(new_name, symbol_id)
        case symbol_id.kind
        when :ivar then new_name.delete_prefix("@")
        when :cvar then new_name.delete_prefix("@@")
        when *METHODS then symbol_id.name.end_with?("=") ? new_name.delete_suffix("=") : new_name
        else new_name
        end
      end

      def renamed(member, word)
        case member.kind
        when :ivar then "@#{word}"
        when :cvar then "@@#{word}"
        when *METHODS then member.name.match?(/\w=\z/) ? "#{word}=" : word
        else word
        end
      end

      # `name=` is no bare call, and its call sites do not write one.
      def writer?(member, name)
        METHODS.include?(member.kind) && member.name.end_with?("=") && name.end_with?("=") &&
          Names::LOCAL.match?(name.delete_suffix("="))
      end

      def not_a_name((member, name)) = "`#{name}` is not a valid #{Names::READABLE.fetch(member.kind, "constant")} name."

      # --- edits ----------------------------------------------------------

      def refused_plan(symbol_id, generation, warning)
        Plan.new(target: symbol_id, warnings: [warning], generation: generation)
      end

      def conflicted_plan(symbol_id, conflicts, generation)
        Plan.new(target: symbol_id, conflicts: conflicts, warnings: [conflicts.map { |conflict| conflict[:reason] }.join("; ")],
                 generation: generation)
      end

      # The name's own range in each declaration, never the whole of it, and
      # each reference that spells the name.
      def locations_for(symbol_id)
        declared = @workspace_index.declarations_with_uri(symbol_id)
                                   .filter_map { |uri, found| [uri, found.name_location, false] if found.name_location }
        used = @reference_index.references(symbol_id, minimum_confidence: :high).select(&:by_name)
                               .map { |found| [found.uri, found.location, found.implicit_hash_value] }
        (declared + used).uniq
      end

      def edits_for(member, new_name)
        locations_for(member).map do |uri, range, implicit_hash_value|
          spelled = member.name.end_with?("=") && !spells_all_of?(member.name, range) ? new_name.delete_suffix("=") : new_name
          spelled = "self.#{spelled}" if METHODS.include?(member.kind) && hidden_by_a_local?(uri, range, spelled)
          { uri: uri, range: range, new_text: edit_text(member, spelled, implicit_hash_value) }
        end
      end

      # `def name=` and `send(:name=)` write the `=`; `order.name = 1` and
      # `attr_writer :name` do not.
      def spells_all_of?(name, range) = range[:end][:character] - range[:start][:character] >= name.encode("UTF-16LE").bytesize / 2

      # A bare call under a name the method around it has a variable by would
      # read the variable.
      def hidden_by_a_local?(uri, range, new_name)
        summary = @workspace_index.summary_for_uri(uri) or return false
        call = summary.reference_candidates.find { |found| found.location == range && found.kind == :method_call }
        return false unless call && call.receiver.nil?

        around = @conflicts.method_around(summary, range)
        summary.reference_candidates.any? do |found|
          found.kind == :local_variable && found.name == new_name && @conflicts.within?(around, found.location)
        end
      end

      # **Ruby's `{ name: }` / `take(name:)` shorthand is one token doing
      # two jobs**, the key and the value. The key stays what it is and the
      # new name is written after it:
      #
      #   $ ruby -e '
      #   def take(name:) = name
      #   label = "n"
      #   p({ name: label })
      #   p take(name: label)
      #   '
      #   # => {name: "n"}
      #   # => "n"
      #   # ruby 3.4.10
      def edit_text(symbol_id, new_name, implicit_hash_value)
        return new_name unless implicit_hash_value
        return "#{new_name}: #{simple_name(symbol_id)}" if symbol_id.kind == :keyword

        "#{simple_name(symbol_id)}: #{new_name}"
      end

      # `take(name:)` in the method that has the `name:` of its own, or in an
      # override: the key and the variable both change.
      def both_sides(edit, new_name) = edit.merge(new_text: "#{new_name}:")

      def may_be_sent_to?(owner, writer)
        !writer.nil? && (Index::SymbolId.qualify_owner(writer) == owner || @relations.related?(owner, writer))
      end

      # What a call of `name` may run: `Foo.new` runs `initialize`, and a
      # job's `perform_later` its `perform`.
      def called_as(name) = [name, ("initialize" if name == "new"), ("perform" if name.start_with?("perform_"))].compact

      # Where a method of the family's names is called and nothing says on
      # what.
      def untouched(family, edits)
        owners = family.select { |member| METHODS.include?(member.kind) }.group_by(&:name).transform_values { |found| found.map(&:owner) }
        names = owners.keys.to_set
        shared = family.select { |member| member.kind == :ivar }.to_set(&:name)
        constants = family.select { |member| %i[class module constant].include?(member.kind) }.to_set { |member| simple_name(member) }
        keywords = family.select { |member| member.kind == :keyword }.to_set { |member| [member.name, @family.method_of(member).name] }
        return [] if [names, shared, constants, keywords].all?(&:empty?)

        edited = edits.to_set { |edit| [edit[:uri], edit[:range]] }
        @workspace_index.own_summaries.flat_map do |summary|
          # A template two controllers draw has neither for its own.
          shared_here = summary.uri.end_with?(".erb") ? shared : []
          called = summary.reference_candidates.select do |found|
            case found.kind
            when :method_call, :method_name then names.include?(found.name)
            when :ivar then shared_here.include?(found.name)
            when :constant_name then found.receiver && constants.include?(found.name)
            when :symbol then owners.fetch(found.name, []).any? { |owner| may_be_sent_to?(owner, found.owner) }
            when :keyword then called_as(found.arguments[:method]).any? { |name| keywords.include?([found.name, name]) }
            end
          end
          next [] if called.empty?

          known = @reference_index.references_in(summary.uri, called).select { |found| found.symbol_id.owner }
                                  .to_set { |found| [found.kind, found.location] }
          called.reject { |found| known.include?([found.kind, found.location]) || edited.include?([summary.uri, found.location]) }
                .map(&:location).uniq.map { |range| { uri: summary.uri, range: range } }
        end
      end
    end
  end
end
