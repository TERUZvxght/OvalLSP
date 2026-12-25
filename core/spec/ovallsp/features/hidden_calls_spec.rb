# frozen_string_literal: true

require "ovallsp"
require_relative "../../support/cursor_requests"

# What a method calls without writing a call to it by name, and what an
# argument is called where the method taking it is `initialize`.
RSpec.describe "calls that are not written as calls", :cursor do
  def callees(source)
    item = request(:prepare_call_hierarchy_result, source).first
    server.send(:outgoing_calls_result, item: item).map { |call| "#{call[:to][:name]}:#{call[:to][:range][:start][:line] + 1}" }
  end

  it "lists the method that super reaches, with and without arguments" do
    parent = "class Parent\n  def go(a) = a\nend\n"

    expect(callees("#{parent}class Child < Parent\n  def g|>o(a)\n    super\n  end\nend\n")).to eq(["go:2"])
    expect(callees("#{parent}class Child < Parent\n  def g|>o(a)\n    super(a)\n  end\nend\n")).to eq(["go:2"])
  end

  it "lists the class method that super reaches" do
    expect(callees("class Parent\n  def go = 1\n  def self.go = 1\nend\nclass Child < Parent\n  def self.g|>o = super\nend\n")).to eq(["go:3"])
  end

  it "lists a method named to send" do
    expect(callees("class T\n  def one = 1\n  def g|>o\n    send(:one)\n  end\nend\n")).to eq(["one:2"])
  end

  it "lists a method named for each element" do
    expect(callees("class T\n  def one = 1\n  def g|>o = [T.new].map(&:one)\nend\n")).to eq(["one:2"])
  end

  it "lists initialize where an object is made" do
    expect(callees("class T\n  def initialize(a) = 1\nend\nclass U\n  def g|>o = T.new(1)\nend\n")).to include("initialize:2")
  end

  it "leaves out what a method defined inside it calls" do
    expect(callees("class T\n  def one = 1\n  def g|>o\n    def inner = send(:one)\n  end\nend\n")).to eq([])
  end

  describe "the hints beside a call" do
    def hints(source)
      open_file(server, CursorRequests::MAIN_URI, source)
      range = { start: { line: 0, character: 0 }, end: { line: 99, character: 0 } }
      server.send(:inlay_hint_result, textDocument: { uri: CursorRequests::MAIN_URI }, range: range).map { |hint| hint[:label] }
    end

    it "names what initialize calls its arguments" do
      expect(hints("class T\n  def initialize(width, height) = 1\nend\nT.new(1, 2)\n")).to eq(["width:", "height:"])
    end

    it "names what a new of the class's own calls them" do
      expect(hints("class T\n  def self.new(size) = super()\n  def initialize = 1\nend\nT.new(1)\n")).to eq(["size:"])
    end

    it "shows a type with its elements, and both sides of a multiple assignment" do
      expect(hints("a, b = 1, 'x'\nc = [1]\n")).to eq([": Integer", ": String", ": Array[Integer]"])
    end

    it "shows no type that is only nil or not known" do
      expect(hints("a = nil\nb = whatever(1)\n")).to eq([])
    end
  end
end
