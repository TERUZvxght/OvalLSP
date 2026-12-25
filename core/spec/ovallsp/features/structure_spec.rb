# frozen_string_literal: true

# What is read off the shape of the code: folds, growing selections, and
# which class is built from which.
RSpec.describe "Code structure", :cursor do
  def folds(source)
    open_file(server, CursorRequests::MAIN_URI, source)
    server.send(:folding_range_result, { textDocument: { uri: CursorRequests::MAIN_URI } })
          .map { |fold| [fold[:startLine] + 1, fold[:endLine] + 1, fold[:kind]].compact }
  end

  it "folds a body down to the line that closes it" do
    expect(folds("class A\n  def go\n    [1].each do |x|\n      x\n    end\n  end\nend\n")).to eq([[1, 6], [2, 5], [3, 4]])
  end

  it "folds each branch by itself" do
    expect(folds("if a\n  1\nelsif b\n  2\nelse\n  3\nend\n")).to eq([[1, 2], [3, 4], [5, 6]])
  end

  it "folds comments, requires and heredocs" do
    source = "# one\n# two\n\nrequire \"a\"\nrequire \"b\"\n\nx = <<~TEXT\n  a\nTEXT\n"

    expect(folds(source)).to eq([[1, 2, "comment"], [4, 5, "imports"], [7, 8]])
  end

  it "folds a call's arguments and leaves its closing line" do
    expect(folds("go(\n  1,\n  2\n)\n")).to eq([[1, 3]])
  end

  it "grows a selection from the word to the file" do
    open_file(server, CursorRequests::MAIN_URI, "a = foo(12)\nb = 1\n")
    range, = server.send(:selection_range_result,
                         { textDocument: { uri: CursorRequests::MAIN_URI }, positions: [{ line: 0, character: 9 }] })
    widths = []
    while range
      widths << [range[:range][:start][:character], range[:range][:end][:line], range[:range][:end][:character]]
      range = range[:parent]
    end

    expect(widths).to eq([[8, 0, 10], [4, 0, 11], [0, 0, 11], [0, 1, 5]])
  end

  describe "the classes around a class" do
    let(:source) do
      "module Walks\nend\nclass Animal\n  include Walks\n  def name = 1\nend\n" \
        "class Dog < Animal\n  def name = 2\nend\nclass Puppy < Dog\n  def name = 3\nend\nclass Cat < Animal\nend\n"
    end

    def names(items) = items.map { |item| item[:name] }

    def item_at(place)
      request(:prepare_type_hierarchy_result, source.sub(place, place + CursorRequests::CURSOR)).first
    end

    it "answers what a class is built from" do
      expect(names(server.send(:type_hierarchy).supertypes(item_at("class Animal")[:data][:name]))).to eq(["Walks"])
    end

    it "answers what is built from it, one step at a time" do
      name = item_at("class Animal")[:data][:name]

      expect(names(server.send(:type_hierarchy).subtypes(name))).to eq(%w[Cat Dog])
    end

    it "takes the class around the cursor where the cursor is on none" do
      expect(item_at("  def name = 2")[:name]).to eq("Dog")
    end

    it "finds every class below one" do
      found = request(:implementation_result, source.sub("class Animal", "class Animal|>"))

      expect(places(found)).to contain_exactly("main.rb:7", "main.rb:10", "main.rb:13")
    end

    it "finds where a method is written again" do
      found = request(:implementation_result, source.sub("def name", "def name|>"))

      expect(places(found)).to contain_exactly("main.rb:8", "main.rb:11")
    end
  end
end
