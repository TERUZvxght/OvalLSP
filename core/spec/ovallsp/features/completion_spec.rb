# frozen_string_literal: true

# What completion offers where something other than a method of a receiver
# is being written.
RSpec.describe "Completion", :cursor do
  def items(source) = request(:completion_result, source)[:items]
  def labels(source) = items(source).map { |item| item[:label] }

  it "offers what a namespace holds" do
    expect(labels("Shop::|>\n")).to include("Item", "Cart", "Point", "Coord")
    expect(labels("Shop::It|>\n")).to eq(["Item"])
  end

  it "offers what a class holds, and nothing that is not in it" do
    expect(labels("Shop::Cart::|>\n")).to include("LIMIT", "NAMES")
    expect(labels("Shop::Cart::|>\n")).not_to include("String", "Item")
  end

  it "offers the constants a signature declares" do
    expect(labels("File::|>\n")).to include("Stat", "SEPARATOR")
    expect(labels("Stri|>\n")).to include("String", "StringIO")
  end

  it "inserts the path to a constant that needs one" do
    outside = items("Ite|>\n").find { |item| item[:label] == "Item" }
    inside = items("module Shop\n  Ite|>\nend\n").find { |item| item[:label] == "Item" }

    expect([outside[:insertText], inside[:insertText]]).to eq(["Shop::Item", nil])
  end

  it "offers the keywords of the language" do
    expect(labels("def go\n  retu|>\nend\n")).to include("return")
  end

  it "offers the keyword arguments the call still takes" do
    source = "class T\n  def go(alpha:, beta: 1) = 1\n  def x\n    go(alpha: 1, |>)\n  end\nend\n"

    expect(labels(source)).to include("beta:")
    expect(labels(source)).not_to include("alpha:")
  end

  it "offers no keyword argument where a value is being written" do
    expect(labels("class T\n  def go(alpha:) = 1\n  def x = go(alpha: al|>)\nend\n")).not_to include("alpha:")
  end

  it "offers global variables, and replaces the sigil with the name" do
    item = items("$stdo|>\n").find { |found| found[:label] == "$stdout" }

    expect(item[:textEdit]).to eq(range: { start: { line: 0, character: 0 }, end: { line: 0, character: 5 } }, newText: "$stdout")
  end

  {
    "a safe navigation" => "i = Shop::Cart.new.find_item('a')\ni&.|>\n",
    "a line of its own" => "Shop::Item.new('a')\n  .|>\n"
  }.each do |description, source|
    it "offers the receiver's methods after the dot of #{description}" do
      expect(labels(source)).to include("label")
    end
  end

  it "offers every method of a class that has many" do
    many = (1..120).map { |number| "  def step_#{number} = 1\n" }.join

    expect(labels("class Long\n#{many}end\nLong.new.|>\n").grep(/\Astep_/).length).to eq(120)
  end

  it "offers what a proc answers" do
    expect(labels("l = ->(x) { x }\nl.|>\n")).to include("call", "curry")
  end

  it "does not take a range for a call" do
    expect(labels("x = 5\n1..|>\n")).to include("x")
  end

  it "offers, before anything is typed, what the surrounding code names" do
    source = "class T\n  def own = 1\n  def go(given)\n    |>\n  end\nend\n"

    expect(labels(source)).to include("given", "own")
    expect(labels(source)).not_to include("String", "puts")
  end

  it "offers the variables that a superclass or an included module assigns" do
    source = "module Seen\n  def mark = @seen_by = 1\nend\nclass Base\n  def setup = @current = 1\n  def self.boot = @booted = 1\nend\n" \
             "class Child < Base\n  include Seen\n  def go\n    @|>\n  end\nend\n"

    expect(labels(source)).to include("@seen_by", "@current")
    expect(labels(source)).not_to include("@booted")
  end

  describe "a query of a model" do
    model = "class ApplicationRecord < ActiveRecord::Base\nend\nclass Post < ApplicationRecord\n  scope :recent, -> { order(:id) }\n" \
            "  def self.popular = where(a: 1)\n  def body = 1\nend\n"

    it "offers the model's scopes and class methods beside the query's own" do
      expect(labels("#{model}Post.where(a: 1).|>\n")).to include("recent", "popular", "where", "each", "to_sql")
      expect(labels("#{model}Post.where(a: 1).|>\n")).not_to include("body")
    end

    it "goes to a scope called on a query" do
      expect(places(request(:definition_result, "#{model}Post.where(a: 1).rec|>ent\n"))).to eq(["main.rb:4"])
    end
  end
end
