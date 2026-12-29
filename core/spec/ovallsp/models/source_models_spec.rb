# frozen_string_literal: true

require "tmpdir"

# A Rails application's models read from its files, with nothing running.
RSpec.describe Ovallsp::Models::SourceModels, :cursor do
  SOURCE_MODELS_SCHEMA = <<~RUBY
    ActiveRecord::Schema[7.1].define(version: 2024_01_01_000000) do
      create_table "customers", force: :cascade do |t|
        t.string "name", null: false
        t.string "nickname"
        t.integer "status", null: false
        t.text "preferences"
        t.datetime "created_at", null: false
      end

      create_table "purchase_orders", id: :uuid, force: :cascade do |t|
        t.bigint "customer_id", null: false
        t.decimal "total", precision: 10
        t.string "tags", array: true
        t.index ["customer_id"], name: "index_orders"
        t.timestamps
      end
    end
  RUBY

  SOURCE_MODELS_FILES = {
    "db/schema.rb" => SOURCE_MODELS_SCHEMA,
    "app/models/application_record.rb" => "class ApplicationRecord < ActiveRecord::Base\n  self.abstract_class = true\nend\n",
    "app/models/customer.rb" => <<~RUBY,
      class Customer < ApplicationRecord
        has_many :orders, class_name: "Sales::Order", dependent: :destroy
        has_one :last_order, class_name: "Sales::Order"
        belongs_to :owner, polymorphic: true
        enum :status, { active: 0, lapsed: 1 }, prefix: :is
        serialize :preferences, coder: JSON
        attribute :age, :integer
        def label = name.upcase
      end
    RUBY
    "app/models/sales/order.rb" => <<~RUBY,
      module Sales
        class Order < ApplicationRecord
          self.table_name = "purchase_orders"
          belongs_to :customer
          belongs_to :referrer, class_name: "Customer", optional: true
        end
      end
    RUBY
    "app/models/vip.rb" => "class Vip < Customer\nend\n"
  }.freeze

  around do |example|
    Dir.mktmpdir do |root|
      @root = File.realpath(root)
      example.run
    end
  end

  def write(path, text)
    file = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, text)
    Ovallsp::UriUtil.from_path(file)
  end

  before do
    server.instance_variable_set(:@workspace_root, @root)
    SOURCE_MODELS_FILES.each { |path, text| write(path, text).then { |uri| open_file(server, uri, text) if path.end_with?(".rb") && !path.start_with?("db") } }
    server.send(:refresh_source_models)
  end

  def type_of(expression)
    server.instance_variable_set(:@markdown_hover, false)
    request(:hover_result, "value = #{expression}\nval|>ue\n")&.dig(:contents, :value)
  end

  {
    "Customer.new.name" => "String",
    "Customer.find(1).nickname" => "String | nil",
    "Customer.new.id" => "Integer",
    "Customer.new.created_at" => "Time",
    "Customer.new.label" => "String",
    "Customer.new.orders" => "CollectionProxy[Sales::Order]",
    "Customer.new.orders.first" => "Sales::Order | nil",
    "Customer.new.last_order" => "Sales::Order | nil",
    "Sales::Order.new.customer" => "Customer",
    "Sales::Order.new.customer.name" => "String",
    "Sales::Order.new.referrer" => "Customer | nil",
    "Sales::Order.new.id" => "String",
    "Sales::Order.new.total" => "BigDecimal | nil",
    "Sales::Order.new.updated_at" => "Time",
    "Customer.new.status" => "String",
    "Customer.new.age" => "Integer | nil",
    "Customer.new.is_lapsed!" => "Boolean",
    "Customer.is_lapsed.first" => "Customer | nil",
    "Customer.not_is_lapsed" => "Relation[Customer]",
    "Customer.statuses" => "Hash",
    "Vip.new.name" => "String",
    "Vip.new.orders" => "CollectionProxy[Sales::Order]"
  }.each do |expression, type|
    it "knows #{expression}" do
      expect(type_of(expression)).to eq(type)
    end
  end

  it "says nothing of an association with no one class, or an attribute stored as something else" do
    expect([type_of("Customer.new.owner"), type_of("Customer.new.preferences")]).to eq([nil, nil])
  end

  it "keeps what the class makes of a column when the application answers" do
    server.instance_variable_get(:@model_registry).replace(
      "Customer" => { tableName: "customers", columns: [{ name: "status", type: "integer", null: false }], associations: [] }
    )

    expect(type_of("Customer.new.status")).to eq("String")
  end

  it "offers a model's columns and associations" do
    labels = request(:completion_result, "Customer.new.|>\n")[:items].map { |item| item[:label] }

    expect(labels).to include("nickname", "orders", "label")
  end

  it "goes from a column to the schema, and from an association to its declaration" do
    column = places(request(:definition_result, "Customer.new.nick|>name\n"))
    association = places(request(:definition_result, "Sales::Order.new.refer|>rer\n"))

    expect([column, association]).to eq([["schema.rb:4"], ["order.rb:5"]])
  end

  it "reads the schema again when it changes" do
    write("db/schema.rb", SOURCE_MODELS_SCHEMA.sub('t.string "nickname"', 't.integer "nickname"'))
    File.utime(Time.now + 5, Time.now + 5, File.join(@root, "db/schema.rb"))
    server.send(:handle_did_change_watched_files, { changes: [{ uri: Ovallsp::UriUtil.from_path(File.join(@root, "db/schema.rb")), type: 2 }] })

    expect(type_of("Customer.new.nickname")).to eq("Integer | nil")
  end

  it "lets the running application say otherwise" do
    server.instance_variable_get(:@model_registry).replace(
      "Customer" => { tableName: "customers", columns: [{ name: "name", type: "integer", null: false }], associations: [] }
    )

    expect(type_of("Customer.new.name")).to eq("Integer")
  end

  it "does not report a name it may simply not have read" do
    document = Ovallsp::TextDocument.new(uri: "file:///use.rb", text: "Customer.new.unheard_of\n", version: 1, language_id: "ruby")
    context = server.instance_variable_get(:@analysis).semantic_context(route_registry: Ovallsp::Routes::RouteRegistry.new)

    expect(Ovallsp::Diagnostics::Engine.new.analyze(document: document, semantic_context: context)).to be_empty
  end
end
