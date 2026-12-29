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

  # `odd` and `even` ask for each other, and `leaf` is only ever reached
  # through them.
  it "answers again after a method reached only through a recursion changes" do
    rest = "class Pair\n  def odd(n) = n ? even(n) : 1\n  def even(n) = n ? odd(n) : leaf\nend\n"
    open_file("pair.rb", rest)
    open_file("leaf.rb", "class Pair\n  def leaf = 1\nend\n")
    expect(answer("::Pair", "odd")).to eq("Integer")

    change("leaf.rb", "class Pair\n  def leaf = :leaf\nend\n")

    expect(answer("::Pair", "odd")).to eq("Integer | Symbol")
  end

  it "asks nothing again but what leaned on the method that changed" do
    text = "class Box\n  def width = 1\n  def twice = width\n  def name = 'box'\n  def tall = @tall\nend\n"
    open_file("box.rb", text)
    %w[width twice name tall].each { |name| answer("::Box", name) }
    kept = ->(name) { store.fetch(Ovallsp::Index::SymbolId.new(kind: :instance_method, owner: "::Box", name: name, discriminator: nil)) }

    change("box.rb", "# A line above moves every method.\n#{text.sub('width = 1', 'width = 2.0')}")

    expect(%w[width twice name tall].select { |name| kept.(name) }).to eq(%w[name tall])
  end

  def kept?(owner, name)
    !store.fetch(Ovallsp::Index::SymbolId.new(kind: :instance_method, owner: owner, name: name, discriminator: nil)).nil?
  end

  # What most typing does: the method being written still answers what it
  # did, so what leans on it is not read again.
  it "keeps what leans on a method that still answers the same" do
    open_file("box.rb", "class Box\n  def width = 1\n  def twice = width\nend\n")
    answer("::Box", "twice")

    change("box.rb", "class Box\n  def width = 1 + 2\n  def twice = width\nend\n")
    answer("::Box", "width")

    expect(kept?("::Box", "twice")).to be(true)
  end

  # Its name is known from the index as well; its type is not.
  it "knows the type of a variable that is only assigned where it is still nil" do
    text = "class Box\n  def rows = @rows ||= [1]\n  def go\n    @\n  end\nend\n"
    open_file("box.rb", text)
    document = server.instance_variable_get(:@document_store).fetch(uri: uri_of("box.rb"))
    scope = server.instance_variable_get(:@local_inferencer).scope_at(document, { line: 3, character: 5 })

    expect(scope.ivars["@rows"].to_s).to eq("Array[Integer]")
  end

  # What `of` answers says nothing of its argument either way; the body it
  # is read with for this one call does.
  it "asks again about a call that answers by its argument" do
    open_file("box.rb", "class Box\n  def of(x) = @unset\n  def width = of(1)\nend\n")
    expect(answer("::Box", "width")).to eq("Unknown")

    change("box.rb", "class Box\n  def of(x) = x\n  def width = of(1)\nend\n")

    expect(answer("::Box", "width")).to eq("Integer")
  end

  # `width` is what `twice` says it is, which is what `width` said: nothing
  # but the old answer says Integer any more.
  it "does not keep an answer that only itself still says" do
    open_file("box.rb", "class Box\n  def width = 1\n  def twice = width\nend\n")
    expect(answer("::Box", "twice")).to eq("Integer")

    change("box.rb", "class Box\n  def width = twice\n  def twice = width\nend\n")

    expect(answer("::Box", "twice")).to eq("Unknown")
  end

  it "answers every method of a circle the same, whichever is asked about first" do
    text = "class Ring\n  def a(n) = n ? b(n) : 1\n  def b(n) = n ? c(n) : :two\n  def c(n) = n ? a(n) : 3.0\nend\n"
    answers = %w[a b c].permutation.map do |order|
      store.clear
      open_file("ring.rb", text)
      order.to_h { |name| [name, answer("::Ring", name)] }.sort
    end

    expect(answers.uniq).to eq([[%w[a b c].map { |name| [name, "Float | Integer | Symbol"] }].flatten(1)])
  end

  # The line being typed does not parse, and what follows it is still the
  # rest of the class.
  it "still knows the rest of a class while a line of it is half written" do
    open_file("box.rb", "class Box\n  def go\n    \n  end\n  def width = 1\nend\nclass Lid\n  def width = :wide\nend\n")
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didChange",
                           params: { textDocument: { uri: uri_of("box.rb"), version: 5 },
                                     contentChanges: [{ range: { start: { line: 2, character: 4 }, end: { line: 2, character: 4 } }, text: "if width." }] })

    expect([answer("::Box", "width"), answer("::Lid", "width")]).to eq(%w[Integer Symbol])
  end
end
