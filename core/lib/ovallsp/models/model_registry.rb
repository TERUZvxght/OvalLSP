# frozen_string_literal: true

require "set"
require_relative "../index/symbol_id"
require_relative "active_record_api"

module Ovallsp
  module Models
    # `nullable` mirrors the Agent's raw `null` column flag as-is (Task
    # 008.5) so it survives into the type model even though nothing
    # widens `ruby_type` to a nil-union yet -- that's LocalInferencer's
    # call to make (currently: `String | nil` for a nullable column,
    # docs/design/tasks/008.5-runtime-and-index-corrections.md), not a
    # reason to drop the information here.
    # `location` is where the application's files say it, when they do.
    # `cast` says the class gives the attribute a type of its own (`enum`,
    # `serialize`, `attribute`), whatever its column holds.
    Column = Data.define(:name, :ruby_type, :nullable, :location, :cast) do
      def initialize(location: nil, cast: false, **) = super
    end
    Association = Data.define(:name, :macro, :class_name, :optional, :location) do
      def initialize(location: nil, **) = super
    end
    # `instance_methods`/`singleton_methods` are what this model adds on
    # top of ActiveRecord::Base, as reported by the Runtime Agent from the
    # loaded class -- attribute and dirty-tracking methods, association
    # accessors, enum predicates, scopes, concerns, own defs. Reported
    # rather than reconstructed from Rails' conventions, which drift.
    ModelInfo = Data.define(:name, :table_name, :columns, :associations, :partial,
                             :instance_methods, :singleton_methods)

    # Standard DB-type -> Ruby-type mapping (docs/03-semantic-engine.md
    # section 7.3). Adapters/plugins can override this later; unmapped
    # column types widen to "Untyped" rather than guessing.
    COLUMN_TYPE_MAP = {
      "integer" => "Integer",
      "bigint" => "Integer",
      "float" => "Float",
      "decimal" => "BigDecimal",
      "boolean" => "Boolean",
      "string" => "String",
      "text" => "String",
      "datetime" => "Time",
      "date" => "Date",
      "json" => "Hash",
      "jsonb" => "Hash",
      "uuid" => "String",
      "citext" => "String",
      "binary" => "String",
      "time" => "Time",
      "timestamp" => "Time",
      "timestamptz" => "Time",
      "hstore" => "Hash",
      "array" => "Array",
      "primary_key" => "Integer"
    }.freeze

    # Holds per-model column/association facts fetched (lazily, one model
    # at a time) via agent/model, keyed by model name so LocalInferencer
    # can resolve `user.company`, `company.orders`, DB-column accessors,
    # and so on (docs/design/tasks/007-active-record-snapshot.md).
    # Populated from a background thread (RailsBootstrap) while the main
    # thread may already be reading it (LocalInferencer). A mutex publishes
    # each payload together with its generation, so reference rebuilds can
    # never observe new model data under an old generation.
    class ModelRegistry
      def initialize
        @models = {}
        # What the application's own files say of its models. The Agent's
        # answer for a class goes before the one here.
        @source_models = {}
        @known = {}
        @active_record_api = ActiveRecordApi::DEFAULT
        @generation = 0
        @mutex = Mutex.new
      end

      def generation = @mutex.synchronize { @generation }

      # Active Record's own API, as reported by the Runtime Agent from the
      # really-loaded classes. Shared by every model, so it is stored once
      # rather than copied into each ModelInfo.
      #
      # Installed only when the Agent actually reports it: a failed or
      # absent report must leave the last known API in place rather than
      # blanking it, exactly as a failed model fetch leaves the last
      # known-good models alone.
      def install_active_record_api(api)
        return if api.nil?

        fetch = ->(key) { Array(api[key.to_sym] || api[key.to_s]).map(&:to_s) }
        instance = fetch.call("instance")
        singleton = fetch.call("singleton")
        return if instance.empty? && singleton.empty?

        @mutex.synchronize do
          @active_record_api = {
            instance: instance, singleton: singleton,
            instance_with_arguments: fetch.call("instanceWithArguments").to_set,
            singleton_with_arguments: fetch.call("singletonWithArguments").to_set
          }
          @generation += 1
        end
      end

      def active_record_api = @mutex.synchronize { @active_record_api }

      # Builds a ModelInfo from an agent/model response's `:result` hash
      # and registers (or overwrites) it in place. `name` is passed
      # separately because a NOT_FOUND/error response has no name to key
      # off reliably. Used for a single live model refresh (Server#refresh_models);
      # #replace is the full-generation counterpart used at bootstrap.
      def register_from_agent_response(name, response)
        info = prepare_replace(name => response).fetch(name)
        @mutex.synchronize do
          @models[lookup_key(name)] = info
          changed_locked
        end
      end

      # Full swap from a generation's worth of agent/model responses,
      # keyed by model name -- a model this generation doesn't include
      # (renamed, deleted, no longer eager-loadable) disappears entirely,
      # the same generation-replace semantics RouteRegistry#replace
      # already gives routes (docs/design/tasks/008.5-runtime-and-index-corrections.md).
      # Deliberately not a per-model merge: a stale entry from a previous
      # generation must never survive just because this generation didn't
      # happen to re-mention it.
      def replace(responses_by_name)
        commit_replace(prepare_replace(responses_by_name))
      end

      # Conversion is deliberately separated from publication. Callers
      # coordinating models with routes/cache state can validate every
      # Agent payload first, then commit only after the whole snapshot is
      # known to be usable.
      def prepare_replace(responses_by_name)
        responses_by_name.to_h { |name, response| [name, build_model_info(name, response)] }
      end

      def commit_replace(replacement)
        @mutex.synchronize do
          @models = replacement.to_h { |name, info| [lookup_key(name), info] }
          changed_locked
        end
      end

      # Atomically applies a partial refresh. `prepared` must come from
      # #prepare_replace, so malformed payloads fail before this method
      # can publish any member of the batch.
      def commit_updates(prepared, removals: [])
        @mutex.synchronize do
          replacement = @models.dup
          removals.each { |name| replacement.delete(lookup_key(name)) }
          prepared.each { |name, info| replacement[lookup_key(name)] = info }
          @models = replacement
          changed_locked
        end
      end

      # Drops one model entirely -- used when the Agent reports NOT_FOUND
      # for a model whose file changed (most often: deleted), so it stops
      # being resolvable for completion/definition/type inference instead
      # of lingering with its last-known columns/associations.
      def remove(name)
        @mutex.synchronize do
          removed = @models.delete(lookup_key(name))
          changed_locked if removed
          removed
        end
      end

      def known_model?(name) = !model(name).nil?

      # Where the source declares a column or an association.
      def member_location(model_name, member)
        model = @mutex.synchronize { @source_models[lookup_key(model_name)] } or return nil

        (model.associations + model.columns).find { |found| found.name == member.to_s }&.location
      end

      def model(name)
        @mutex.synchronize { find_locked(name) }
      end

      # Whether the source says anything it did not say before.
      def replace_source(responses_by_name)
        models = prepare_replace(responses_by_name).transform_keys { |name| lookup_key(name) }
        @mutex.synchronize do
          next false if models == @source_models

          @source_models = models
          changed_locked
          true
        end
      end

      def association(model_name, association_name)
        @mutex.synchronize do
          find_locked(model_name)&.associations&.find { |a| a.name == association_name.to_s }
        end
      end

      def column(model_name, column_name)
        @mutex.synchronize do
          find_locked(model_name)&.columns&.find { |c| c.name == column_name.to_s }
        end
      end

      private

      # The registry is keyed by Rails' own `model.name`, which is always
      # bare (`User`). A constant receiver arrives as whatever the source
      # wrote -- `Prism::ConstantPathNode#full_name` answers `::User` for
      # `::User.find(1)` -- so an exact lookup missed, the finder's type
      # was lost, and the Agent-backed model check went quiet for that
      # receiver without saying so.
      #
      # Both sides of the map, not just reads: all four writers
      # (`commit_replace`, `commit_updates` and its `removals:`,
      # `register_from_agent_response`, `remove`) key through this, as do
      # the four lookups. Every writer today feeds a bare Rails
      # `model.name`, so this changes no answer now -- but a registry that
      # normalises one side only is a registry whose keys depend on which
      # door you came in, and this release is about what that costs.
      #
      # The first attempt normalised `register_from_agent_response` and
      # `remove` -- the two with no caller in `lib/` -- and left the two
      # production actually uses, which made a `::`-keyed entry written
      # through them reachable by *neither* spelling, worse than before.
      # The spec pins all four doors now, not the two that were easy to
      # reach from a unit test (0.1.12).
      #
      # Normalized here rather than at each of the twenty-two call sites,
      # across five subsystems, that reach these four lookup methods, and
      # 0.1.11 was spent on what happens when a rule like this is written
      # at call sites instead of in the one place that knows the keys.
      # Only a leading `::` is ignored, so `Admin::User` stays a different
      # class.
      def find_locked(name) = @known[lookup_key(name)]

      def changed_locked
        @generation += 1
        @known = @source_models.merge(@models) do |_name, source, reported|
          cast = source.columns.select(&:cast).to_h { |column| [column.name, column] }
          next reported if cast.empty?

          reported.with(columns: reported.columns.map { |column| cast.fetch(column.name, column) })
        end
      end

      def lookup_key(name)
        Index::SymbolId.bare_name(name)
      end

      def build_model_info(name, response)
        columns = (response[:columns] || []).map do |c|
          Column.new(
            name: c[:name].to_s, ruby_type: COLUMN_TYPE_MAP.fetch(c[:type].to_s, "Untyped"),
            nullable: c[:null] != false, location: c[:location], cast: c[:cast] == true
          )
        end
        associations = (response[:associations] || []).map do |a|
          Association.new(
            name: a[:name].to_s, macro: a[:macro].to_sym, class_name: a[:className].to_s,
            optional: a[:optional] != false, location: a[:location]
          )
        end

        ModelInfo.new(
          name: name, table_name: response[:tableName], columns: columns, associations: associations,
          partial: response[:partial] == true,
          instance_methods: Array(response[:instanceMethods]).map(&:to_s),
          singleton_methods: Array(response[:singletonMethods]).map(&:to_s)
        )
      end
    end
  end
end
