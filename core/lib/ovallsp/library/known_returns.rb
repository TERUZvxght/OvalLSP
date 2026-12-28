# frozen_string_literal: true

require "rbs"
require_relative "../index/symbol_id"
require_relative "../signatures/type_converter"

module Ovallsp
  module Library
    # What Rails answers where its source does not say so: an accessor
    # somebody else fills in while booting, a method that hands on whatever
    # an adapter, a proc or a `method_missing` produced. Each is what the
    # Rails guides document, written as an RBS type.
    module KnownReturns
      TABLE = {
        # A row is an Array or a CSV::Row, by `headers:`.
        "CSV" => { singleton: { parse_line: "untyped", parse: "untyped" } },
        "Gem" => { singleton: { loaded_specs: "::Hash[::String, ::Gem::Specification]" } },
        "Rails" => {
          singleton: {
            root: "::Pathname", public_path: "::Pathname", env: "::ActiveSupport::EnvironmentInquirer",
            logger: "::ActiveSupport::BroadcastLogger", application: "::Rails::Application",
            cache: "::ActiveSupport::Cache::Store", configuration: "::Rails::Application::Configuration",
            error: "::ActiveSupport::ErrorReporter", version: "::String"
          }
        },
        "Rails::Application" => {
          instance: { config: "::Rails::Application::Configuration", credentials: "::ActiveSupport::EncryptedConfiguration",
                      routes: "::ActionDispatch::Routing::RouteSet", secret_key_base: "::String" }
        },
        "Rails::Engine" => { instance: { routes: "::ActionDispatch::Routing::RouteSet", root: "::Pathname" } },
        "ActionController::Metal" => {
          instance: { request: "::ActionDispatch::Request", response: "::ActionDispatch::Response",
                      session: "::ActionDispatch::Request::Session", params: "::ActionController::Parameters",
                      controller_name: "::String", head: "void", status: "::Integer", performed?: "bool" },
          singleton: { controller_name: "::String" }
        },
        "AbstractController::Base" => {
          instance: { action_name: "::String", controller_path: "::String" }, singleton: { controller_path: "::String" }
        },
        "ActionController::Cookies" => { instance: { cookies: "::ActionDispatch::Cookies::CookieJar" } },
        "ActionController::Flash" => { instance: { flash: "::ActionDispatch::Flash::FlashHash", redirect_to: "void" } },
        "ActionController::Head" => { instance: { head: "void" } },
        "ActionController::Redirecting" => {
          instance: { redirect_to: "void", redirect_back: "void", redirect_back_or_to: "void", url_from: "::String?" }
        },
        "ActionController::Rendering" => { instance: { render: "void", render_to_string: "::String" } },
        "AbstractController::Rendering" => { instance: { render: "void", render_to_string: "::String" } },
        "AbstractController::Logger" => { instance: { logger: "::ActiveSupport::BroadcastLogger" } },
        "ActionController::Instrumentation" => { instance: { render: "void", redirect_to: "void" } },
        "ActionController::Parameters" => {
          instance: {
            :[] => "untyped", fetch: "untyped", require: "untyped", expect: "untyped", dig: "untyped",
            permit: "::ActionController::Parameters", to_h: "::ActiveSupport::HashWithIndifferentAccess",
            to_unsafe_h: "::ActiveSupport::HashWithIndifferentAccess", key?: "bool", has_key?: "bool", include?: "bool",
            keys: "::Array[::String]", empty?: "bool", permitted?: "bool", merge: "::ActionController::Parameters",
            slice: "::ActionController::Parameters", except: "::ActionController::Parameters", delete: "untyped"
          }
        },
        "ActionDispatch::Request" => {
          instance: {
            headers: "::ActionDispatch::Http::Headers", session: "::ActionDispatch::Request::Session",
            fullpath: "::String", original_url: "::String", original_fullpath: "::String", remote_ip: "::String",
            ip: "::String", request_method: "::String", method: "::String", request_id: "::String?", raw_post: "::String",
            user_agent: "::String?", referer: "::String?", cookie_jar: "::ActionDispatch::Cookies::CookieJar",
            body: "::StringIO", xhr?: "bool", local?: "bool", flash: "::ActionDispatch::Flash::FlashHash",
            parameters: "::ActiveSupport::HashWithIndifferentAccess", params: "::ActiveSupport::HashWithIndifferentAccess"
          }
        },
        "Rack::Request::Helpers" => {
          instance: { path: "::String", path_info: "::String", query_string: "::String", host: "::String",
                      url: "::String", base_url: "::String", scheme: "::String", port: "::Integer",
                      content_type: "::String?", get?: "bool", post?: "bool", put?: "bool", patch?: "bool",
                      delete?: "bool", head?: "bool", ssl?: "bool" }
        },
        "ActionDispatch::Http::Headers" => { instance: { :[] => "untyped", fetch: "untyped", key?: "bool" } },
        "ActionDispatch::Http::URL" => {
          instance: { url: "::String", protocol: "::String", host: "::String", port: "::Integer", domain: "::String?",
                      subdomain: "::String", raw_host_with_port: "::String", host_with_port: "::String" }
        },
        "ActionDispatch::Response" => { instance: { body: "::String", status: "::Integer", code: "::String",
                                                    headers: "untyped", content_type: "::String?" } },
        "DateAndTime::Zones" => { instance: { in_time_zone: "::ActiveSupport::TimeWithZone" } },
        "Time" => {
          singleton: { zone: "::ActiveSupport::TimeZone", current: "::ActiveSupport::TimeWithZone",
                       find_zone: "::ActiveSupport::TimeZone?", find_zone!: "::ActiveSupport::TimeZone" }
        },
        "ActiveSupport::TimeZone" => {
          instance: { now: "::ActiveSupport::TimeWithZone", at: "::ActiveSupport::TimeWithZone",
                      local: "::ActiveSupport::TimeWithZone", parse: "::ActiveSupport::TimeWithZone?",
                      today: "::Date", tomorrow: "::Date", yesterday: "::Date", name: "::String",
                      iso8601: "::ActiveSupport::TimeWithZone", utc_offset: "::Integer" }
        },
        "ActiveSupport::TimeWithZone" => {
          instance: { :+ => "::ActiveSupport::TimeWithZone", :- => "untyped", to_date: "::Date", to_time: "::Time",
                      to_s: "::String", iso8601: "::String", strftime: "::String", utc: "::Time", to_i: "::Integer",
                      zone: "::String", year: "::Integer", month: "::Integer", day: "::Integer", hour: "::Integer",
                      min: "::Integer", sec: "::Integer" }
        },
        "ActiveSupport::Duration" => {
          instance: { ago: "::ActiveSupport::TimeWithZone", since: "::ActiveSupport::TimeWithZone",
                      from_now: "::ActiveSupport::TimeWithZone", before: "::ActiveSupport::TimeWithZone",
                      after: "::ActiveSupport::TimeWithZone", until: "::ActiveSupport::TimeWithZone",
                      to_i: "::Integer", to_f: "::Float", in_seconds: "::Integer", in_minutes: "::Float",
                      in_hours: "::Float", in_days: "::Float", iso8601: "::String" }
        },
        "DateAndTime::Calculations" => {
          instance: %i[
            beginning_of_day end_of_day beginning_of_week end_of_week beginning_of_month end_of_month
            beginning_of_quarter end_of_quarter beginning_of_year end_of_year next_week prev_week next_month
            prev_month last_month next_year prev_year last_year yesterday tomorrow days_ago days_since weeks_ago
            weeks_since months_ago months_since years_ago years_since monday sunday next_day prev_day
            next_weekday prev_weekday next_occurring prev_occurring at_beginning_of_month at_end_of_month
          ].to_h { |name| [name, "self"] }.merge(
            %i[today? past? future? tomorrow? yesterday? on_weekend? on_weekday? before? after?].to_h { |name| [name, "bool"] }
          )
        },
        "Date" => {
          instance: { beginning_of_day: "::ActiveSupport::TimeWithZone", end_of_day: "::ActiveSupport::TimeWithZone",
                      change: "self", advance: "self" },
          singleton: { current: "::Date", tomorrow: "::Date", yesterday: "::Date" }
        },
        "Numeric" => {
          instance: %i[bytes byte kilobytes kilobyte megabytes megabyte gigabytes gigabyte terabytes terabyte]
            .to_h { |name| [name, "::Integer"] }
        },
        "String" => {
          instance: { html_safe: "::ActiveSupport::SafeBuffer", constantize: "untyped", safe_constantize: "untyped",
                      parameterize: "::String", truncate: "::String", pluralize: "::String", to_time: "::Time?",
                      to_date: "::Date?", to_datetime: "::DateTime?", in_time_zone: "::ActiveSupport::TimeWithZone?",
                      inquiry: "::ActiveSupport::StringInquirer" }
        },
        "Object" => {
          instance: { presence: "self?", to_query: "::String", to_param: "::String", blank?: "bool", present?: "bool",
                      in?: "bool", with_options: "untyped", try: "untyped", try!: "untyped",
                      instance_values: "::Hash[::String, untyped]", as_json: "untyped", to_json: "::String" }
        },
        "Array" => {
          instance: { second: "untyped", third: "untyped", fourth: "untyped", fifth: "untyped", to_sentence: "::String",
                      in_groups_of: "::Array[self]", in_groups: "::Array[self]", extract_options!: "::Hash[untyped, untyped]",
                      including: "self", excluding: "self", without: "self", from: "self", to: "self" }
        },
        "Hash" => {
          instance: { with_indifferent_access: "::ActiveSupport::HashWithIndifferentAccess", deep_merge: "self",
                      deep_dup: "self", reverse_merge: "self", stringify_keys: "::Hash[::String, untyped]",
                      deep_stringify_keys: "::Hash[::String, untyped]", symbolize_keys: "::Hash[::Symbol, untyped]",
                      deep_symbolize_keys: "::Hash[::Symbol, untyped]", to_query: "::String" }
        },
        "Enumerable" => { instance: { index_by: "::Hash[untyped, untyped]", index_with: "::Hash[untyped, untyped]",
                                      many?: "bool", exclude?: "bool", pluck: "::Array[untyped]" } },
        # A key that names a whole branch of the translations answers a Hash.
        "I18n::Base" => { instance: { t: "::String | untyped", translate: "::String | untyped", l: "::String",
                                      localize: "::String", locale: "::Symbol" } },
        "AbstractController::Translation" => { instance: { t: "::String | untyped", translate: "::String | untyped",
                                                           l: "::String", localize: "::String" } },
        "ActiveRecord::Persistence" => {
          instance: { update: "bool", update!: "bool", destroy: "self", destroy!: "self", delete: "self", reload: "self",
                      update_columns: "bool", update_column: "bool", update_attribute: "bool", toggle: "self",
                      toggle!: "bool", touch: "bool", increment: "self", increment!: "self", decrement: "self",
                      decrement!: "self", new_record?: "bool", persisted?: "bool", destroyed?: "bool", becomes: "untyped" }
        },
        "ActiveRecord::Persistence::ClassMethods" => {
          instance: { create: "instance", create!: "instance", build: "instance" }
        },
        "ActiveRecord::Validations" => { instance: { valid?: "bool", validate: "bool", save: "bool", save!: "bool" } },
        "ActiveRecord::Transactions" => {
          instance: { save: "bool", save!: "bool", destroy: "self", touch: "bool", with_lock: "untyped" }
        },
        "ActiveRecord::Suppressor" => { instance: { save: "bool", save!: "bool" } },
        "ActiveRecord::AttributeMethods" => {
          instance: { attributes: "::Hash[::String, untyped]", attribute_names: "::Array[::String]",
                      attribute_present?: "bool", has_attribute?: "bool", :[] => "untyped" }
        },
        "ActiveModel::Validations" => { instance: { valid?: "bool", invalid?: "bool", errors: "::ActiveModel::Errors" } },
        "ActiveModel::Errors" => {
          instance: { full_messages: "::Array[::String]", full_messages_for: "::Array[::String]", :[] => "::Array[::String]",
                      messages: "::Hash[::Symbol, ::Array[::String]]", details: "::Hash[::Symbol, untyped]",
                      add: "::ActiveModel::Error", any?: "bool", empty?: "bool", size: "::Integer", count: "::Integer" }
        },
        "ActiveJob::Enqueuing::ClassMethods" => { instance: { perform_later: "untyped" } },
        "ActionMailer::MessageDelivery" => { instance: { deliver_later: "untyped", deliver_now: "untyped" } }
      }.freeze

      module_function

      # The type `symbol_id` answers, "self" and "instance" left as the
      # type parameters a caller binds; nil for a method not listed.
      def type(symbol_id)
        side = symbol_id.kind == :singleton_method ? :singleton : :instance
        written = TABLE.dig(Index::SymbolId.bare_name(symbol_id.owner.to_s), side, symbol_id.name.to_sym)
        written && (CONVERTED[written] ||= Signatures::TypeConverter.convert(RBS::Parser.parse_type(written)))
      end

      CONVERTED = {}
      private_constant :CONVERTED
    end
  end
end
