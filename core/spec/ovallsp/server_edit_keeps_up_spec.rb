# frozen_string_literal: true

# What an edit makes the server ask again, and what it leaves standing:
# every answer has to be what a server that opened the files as they now
# are would give.
RSpec.describe Ovallsp::Server, "following an edit" do
  let(:root) { File.realpath(example_tmpdir) }
  let(:server) do
    described_class.new(input: StringIO.new, output: StringIO.new, logger: Ovallsp::Logger.new(io: StringIO.new),
                        workspace_root: root).tap do |server|
      server.send(:dispatch, jsonrpc: "2.0", id: 1, method: "initialize", params: { capabilities: {} })
    end
  end

  after { server.send(:shutdown_background_tasks) }

  def uri_of(path) = Ovallsp::UriUtil.from_path(File.join(root, path))

  def open_file(path, text)
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didOpen",
                           params: { textDocument: { uri: uri_of(path), text: text, version: 1, languageId: "ruby" } })
  end

  def change(path, text)
    @version = @version.to_i + 2
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didChange",
                           params: { textDocument: { uri: uri_of(path), version: @version }, contentChanges: [{ text: text }] })
  end

  def answer(owner, name)
    id = Ovallsp::Index::SymbolId.new(kind: :instance_method, owner: owner, name: name, discriminator: nil)
    server.instance_variable_get(:@method_analyzer).summarize(symbol_id: id).return_type.to_s
  end

  def store = server.instance_variable_get(:@method_summary_store)

  let(:reader) { "class Reader\n  def width = Box.new.width\n  def of(box) = box.width\n  def passed = of(Box.new)\n  def limit = Box::LIMIT\n  def titled = Titled.new.title\nend\n" }

  # Each edit is of another file than the answer is in.
  {
    "a method it calls" => ["width", "class Box\n  def width = 1\nend\n", "class Box\n  def width = :wide\nend\n", "Integer", "Symbol"],
    "a method it calls on what it was given" => ["passed", "class Box\n  def width = 1\nend\n", "class Box\n  def width = :wide\nend\n", "Integer", "Symbol"],
    "a constant it reads" => ["limit", "class Box\n  LIMIT = 1\nend\n", "class Box\n  LIMIT = :none\nend\n", "Integer", "Symbol"],
    "what a variable is assigned" => ["width", "class Box\n  def initialize\n    @w = 1\n  end\n  def width = @w\nend\n",
                                      "class Box\n  def initialize\n    @w = :wide\n  end\n  def width = @w\nend\n", "Integer", "Symbol"],
    "a variable another method starts to assign" => ["width", "class Box\n  def fill = 1\n  def initialize\n    @w = 1\n  end\n  def width = @w\nend\n",
                                                     "class Box\n  def fill = @w = :wide\n  def initialize\n    @w = 1\n  end\n  def width = @w\nend\n",
                                                     "Integer", "Integer | Symbol"],
    "a comparison that becomes an assignment" => ["width", "class Box\n  def fill = @w == :wide\n  def initialize\n    @w = 1\n  end\n  def width = @w\nend\n",
                                                  "class Box\n  def fill = @w = :wide\n  def initialize\n    @w = 1\n  end\n  def width = @w\nend\n",
                                                  "Integer", "Integer | Symbol"],
    "a method that did not exist" => ["width", "class Box\nend\n", "class Box\n  def width = 1\nend\n", "Unknown", "Integer"],
    "a superclass" => ["width", "class Tall\n  def width = 1\nend\nclass Box\nend\n", "class Tall\n  def width = 1\nend\nclass Box < Tall\nend\n",
                       "Unknown", "Integer"]
  }.each do |what, (name, before, after, was, is)|
    it "answers again after #{what} changes" do
      open_file("box.rb", before)
      open_file("reader.rb", reader)
      expect(answer("::Reader", name)).to eq(was)

      change("box.rb", after)

      expect(answer("::Reader", name)).to eq(is)
    end
  end

  # `odd` and `even` ask for each other, so what one of them answers from
  # inside the other is cut short and is not kept; `leaf` is only ever
  # reached through such an answer.
  it "answers again after a method reached only through a recursion changes" do
    rest = "class Pair\n  def odd(n) = n ? even(n) : 1\n  def even(n) = n ? odd(n) : leaf\nend\n"
    open_file("pair.rb", rest)
    open_file("leaf.rb", "class Pair\n  def leaf = 1\nend\n")
    expect(answer("::Pair", "odd")).to eq("Integer | Unknown")

    change("leaf.rb", "class Pair\n  def leaf = :leaf\nend\n")

    expect(answer("::Pair", "odd")).to eq("Integer | Symbol | Unknown")
  end

  it "asks nothing again but what leaned on the method that changed" do
    text = "class Box\n  def width = 1\n  def twice = width\n  def name = 'box'\n  def tall = @tall\nend\n"
    open_file("box.rb", text)
    %w[width twice name tall].each { |name| answer("::Box", name) }
    kept = ->(name) { store.fetch(Ovallsp::Index::SymbolId.new(kind: :instance_method, owner: "::Box", name: name, discriminator: nil)) }

    change("box.rb", "# A line above moves every method.\n#{text.sub('width = 1', 'width = 2.0')}")

    expect(%w[width twice name tall].select { |name| kept.(name) }).to eq(%w[name tall])
  end
end
