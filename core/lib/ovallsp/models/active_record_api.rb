# frozen_string_literal: true

require "set"

module Ovallsp
  module Models
    # What Active Record gives every model, for when no running application
    # has said so. Most of the class side is delegated from a list or
    # answered by `method_missing`, so reading the gem does not show it.
    module ActiveRecordApi
      # On a class and on a query of it alike.
      QUERY = %w[
        all any? average calculate count create create! create_or_find_by create_or_find_by! create_with delete_all
        delete_by destroy_all destroy_by distinct eager_load excluding exists? extending extract_associated find find_by
        find_by! find_each find_in_batches find_or_create_by find_or_create_by! find_or_initialize_by find_sole_by first
        first! first_or_create first_or_create! first_or_initialize from group having ids in_batches in_order_of includes
        invert_where joins last last! left_joins left_outer_joins limit lock many? maximum merge minimum new none none?
        offset one? optimizer_hints or order pick pluck preload readonly references regroup reorder reselect rewhere
        second select sole strict_loading sum take take! third touch_all unscope update_all where with without
      ].freeze
      QUERY_ONLY = %w[
        and build empty? each load loaded? missing associated not only except reload reset reverse_order size length to_a
        to_sql load_async explain
      ].freeze
      CLASS_ONLY = %w[
        attribute_names column_names columns connection delete destroy find_by_sql human_attribute_name insert insert!
        insert_all insert_all! model_name primary_key reflect_on_all_associations reflect_on_association
        reset_column_information table_name transaction unscoped update upsert upsert_all
      ].freeze
      INSTANCE = %w[
        as_json assign_attributes attribute_present? attributes attributes= cache_key changed changed? changes
        changes_applied decrement decrement! delete destroy destroy! destroyed? dup errors has_changes_to_save? id id=
        increment increment! invalid? marked_for_destruction? new_record? persisted? previous_changes
        previously_new_record? read_attribute readonly! readonly? reload restore_attributes save save! saved_changes
        saved_changes? serializable_hash to_json to_key to_param toggle toggle! touch update update! update_attribute
        update_attribute! update_column update_columns valid? validate validate! with_lock write_attribute
      ].freeze
      NO_ARGUMENTS = (%w[
        all distinct first! last! ids invert_where take! sole none empty? load loaded? reload reset reverse_order size
        length to_a to_sql load_async attribute_names column_names columns connection model_name primary_key
        reset_column_information table_name attributes changed changed? changes changes_applied delete destroy destroy!
        destroyed? dup errors has_changes_to_save? id invalid? marked_for_destruction? new_record? persisted?
        previous_changes previously_new_record? readonly! readonly? restore_attributes save save! saved_changes
        saved_changes? to_key to_param valid? validate validate!
      ]).to_set.freeze

      def self.taking_arguments(names) = names.reject { |name| NO_ARGUMENTS.include?(name) }.to_set

      SINGLETON = (QUERY + CLASS_ONLY).sort.freeze
      RELATION = (QUERY + QUERY_ONLY).sort.freeze

      DEFAULT = {
        instance: INSTANCE, singleton: SINGLETON,
        instance_with_arguments: taking_arguments(INSTANCE), singleton_with_arguments: taking_arguments(SINGLETON)
      }.freeze
    end
  end
end
