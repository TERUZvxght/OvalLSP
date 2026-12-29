# frozen_string_literal: true

# Where fifty methods lean on each other, working out again what they
# answer takes seconds. Nobody who is typing waits for that.
RSpec.describe Ovallsp::Server, "while there is much to work out again" do
  let(:root) { File.realpath(example_tmpdir) }
  let(:output) { StringIO.new }
  let(:server) do
    described_class.new(input: StringIO.new, output: output, logger: Ovallsp::Logger.new(io: StringIO.new),
                        workspace_root: root).tap do |server|
      server.send(:dispatch, jsonrpc: "2.0", id: 1, method: "initialize", params: { capabilities: {} })
    end
  end

  after { server.send(:shutdown_background_tasks) }

  def uri = Ovallsp::UriUtil.from_path(File.join(root, "ring.rb"))

  # `s0` calls `s1` calls ... calls `s0`; `line` is the first line of `s0`.
  def ring(line, finds: "1")
    methods = Array.new(50) { |at| "  def s#{at}(n) = n ? s#{(at + 1) % 50}(n) : #{at == 30 ? finds : 1}\n" }
    "class Ring\n  def go(n)\n    #{line}\n    s1(n)\n  end\n#{methods.join}  def s0(n) = go(n)\nend\n".sub("  def s0(n) = n ? s1(n) : 1\n", "")
  end

  def change(text, version)
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didChange",
                           params: { textDocument: { uri: uri, version: version }, contentChanges: [{ text: text }] })
  end

  def completed(line, character)
    server.send(:completion_result, textDocument: { uri: uri }, position: { line: line, character: character })[:items].map { |item| item[:label] }
  end

  def type_of(name, analyzer = server.instance_variable_get(:@method_analyzer)) = type_in("::Ring", name, analyzer)

  def type_in(owner, name, analyzer = server.instance_variable_get(:@method_analyzer))
    id = Ovallsp::Index::SymbolId.new(kind: :instance_method, owner: owner, name: name, discriminator: nil)
    analyzer.summarize(symbol_id: id).return_type.to_s
  end

  def offered(name) = type_of(name, server.instance_variable_get(:@analysis).guessing_inferencer.services.method_analyzer)

  def store = server.instance_variable_get(:@method_summary_store)
  def published = output.string.scan("publishDiagnostics").length

  def opened
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didOpen",
                           params: { textDocument: { uri: uri, text: ring("nil"), version: 1, languageId: "ruby" } })
    type_of("s1")
  end

  it "completes with what was known before the edit, and works it out afterwards" do
    opened
    change(ring("x = s1(n)\n    x."), 2)

    expect(completed(3, 6)).to include("times", "succ")
    expect(store).to be_behind

    change(ring("x = s1(n)\n    x", finds: ":late"), 3)
    expect(type_of("s1")).to eq("Integer | Symbol")
    expect(store).not_to be_behind
    change(ring("x = s1(n)\n    x.", finds: ":late"), 4)
    expect(completed(3, 6)).to include("times", "to_proc")
  end

  # A class that includes something else may answer anything differently.
  it "does so where the edit leaves nothing standing" do
    opened
    change(ring("x = s1(n)\n    x.").sub("class Ring\n", "class Ring\n  include Comparable\n"), 2)

    expect(completed(4, 6)).to include("times")
    expect(store).to be_behind
    change(ring("nil").sub("class Ring\n", "class Ring\n  include Comparable\n"), 3)
    expect(type_of("s1")).to eq("Integer")
    expect(store).not_to be_behind
  end

  # `far` is a long way to go, and the line above it is not.
  it "completes without following a method further than is quick" do
    far = Array.new(400) { |at| "  def f#{at} = [#{(["1.to_s"] * 30).join(", ")}, f#{at + 1}]\n" }.join
    text = "class Far\n  def go\n    f0\n    1.\n  end\n#{far}  def f400 = 1\nend\n"
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didOpen",
                           params: { textDocument: { uri: uri, text: text, version: 1, languageId: "ruby" } })
    steps = 0
    allow(Ovallsp::Interruption).to receive(:step) { steps += 1 }

    expect(completed(3, 6)).to include("times")
    expect(steps).to be < 16_000
  end

  # Each of thirty methods goes a long way by itself.
  it "allows a file no more than it allows one method of it" do
    ways = Array.new(30) do |way|
      steps = Array.new(20) { |at| "  def w#{way}_#{at}\n    #{(["1.to_s"] * 30).join("; ")}\n    w#{way}_#{at + 1}\n  end\n" }.join
      "  def set#{way} = @kept = w#{way}_0\n#{steps}  def w#{way}_20 = 1\n"
    end
    text = "class Far\n  def go\n    @kept.\n  end\n#{ways.join}end\n"
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didOpen",
                           params: { textDocument: { uri: uri, text: text, version: 1, languageId: "ruby" } })
    steps = 0
    allow(Ovallsp::Interruption).to receive(:step) { steps += 1 }

    completed(2, 10)
    expect(steps).to be < 16_000

    server.send(:drain_settled_analyses)
    expect(completed(2, 10)).to include("times")
    document = server.instance_variable_get(:@document_store).fetch(uri: uri)
    scope = server.instance_variable_get(:@query_service).likely_scope_at(document, { line: 2, character: 10 })
    expect(scope.ivars["@kept"].to_s).to eq("Integer")
  end

  # Read for its arguments, a method costs what it does each time.
  it "counts what reading a method for each call's arguments takes" do
    kinds = ["1", "'a'", ":a", "1.5", "[1]", "{ a: 1 }", "1..2"]
    calls = kinds.product(kinds).map { |pair| "    pick(#{pair.join(", ")})\n" }.join
    text = "class Far\n  def pick(one, two)\n    #{(["1.to_s"] * 200).join("; ")}\n    one || two\n  end\n  def go\n#{calls}    1.\n  end\nend\n"
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didOpen",
                           params: { textDocument: { uri: uri, text: text, version: 1, languageId: "ruby" } })
    steps = 0
    allow(Ovallsp::Interruption).to receive(:step) { steps += 1 }

    expect(completed(55, 6)).to include("times")
    expect(steps).to be < 16_000
  end

  # What a completion had no time to find out is still to be found out.
  it "takes nothing it had to leave unread for an answer" do
    deep = Array.new(400) { |at| "  def f#{at}\n    #{(["1.to_s"] * 30).join("; ")}\n    f#{at + 1}\n  end\n" }.join
    text = "class Far\n  def go\n    f0.\n  end\n#{deep}  def f400 = 1\nend\n"
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didOpen",
                           params: { textDocument: { uri: uri, text: text, version: 1, languageId: "ruby" } })
    completed(2, 7)

    expect(type_in("::Far", "f0")).to eq("Integer")
  end

  # The answers that rest on guesses are worked out again as well, and no
  # sooner than there is time to.
  it "has what it goes by for guessing caught up when nobody is asking" do
    guessed = ->(text, version) { change(text.gsub("(n)", "(order)").gsub("n ?", "order ?"), version) }
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didOpen",
                           params: { textDocument: { uri: uri, text: "", version: 1, languageId: "ruby" } })
    guessed.call(ring("nil", finds: "order"), 2)
    server.send(:drain_settled_analyses)
    twin = store.twin
    guessed.call(ring("x = s1(n)\n    x.to_s", finds: "[order]"), 3)
    type_of("s1")
    expect(twin).to be_behind

    completed(3, 6)
    expect(twin).to be_behind

    server.send(:drain_settled_analyses)
    expect(twin).not_to be_behind
    expect(offered("s1")).to include("Array")
  end

  # That nothing said what `kept` answers is no reason not to guess it.
  it "still guesses what was not known before the edit either" do
    opened
    text = ->(line) { ring(line).sub("class Ring\n", "class Ring\n  def initialize(name) = @name = name\n  def kept = @name\n") }
    change(text.call("nil"), 2)
    expect(type_of("kept")).to eq("Unknown")

    change(text.call("kept.").sub("def kept = @name", "def kept = (nil; @name)"), 3)
    expect(completed(4, 9)).to include("upcase")
  end

  # What was offered while it was behind rests on what was known before.
  # `fresh` is new, so what it answers can only have been found meanwhile.
  it "goes on with nothing it found meanwhile" do
    opened
    change(ring("x = fresh(n)\n    x.to_s", finds: ":late").sub("class Ring\n", "class Ring\n  def fresh(n) = s1(n)\n"), 2)
    expect(completed(4, 6)).to include("times")
    expect(offered("fresh")).to eq("Integer")

    type_of("s1")

    expect(offered("fresh")).to eq("Integer | Symbol")
  end

  describe "the diagnostics" do
    let(:waiting) { [] }

    before do
      asked = waiting
      server.instance_variable_get(:@reader).define_singleton_method(:input_ready?) { asked.shift || false }
      opened
      server.send(:drain_settled_analyses)
      store.clear
    end

    it "give way to whoever asks something, and are begun again" do
      change(ring("zork"), 2)
      before = published
      waiting << true

      server.send(:drain_settled_analyses)
      expect(published).to eq(before)

      server.send(:drain_settled_analyses)
      expect(published).to eq(before + 1)
      expect(output.string).to include("zork")
    end

    it "are put off only so long, and then one buffer at a time" do
      now = 100
      allow(server).to receive(:seconds) { now }
      server.instance_variable_get(:@reader).define_singleton_method(:input_ready?) { true }
      change(ring("zork"), 2)
      before = published

      10.times { server.send(:drain_settled_analyses) }
      expect(published).to eq(before)

      now += described_class::LONGEST_WAIT
      2.times do |time|
        server.send(:drain_settled_analyses)
        change(ring("zork#{time}"), 3 + time)
      end
      expect(published).to eq(before + 1)
    end

    # Interrupted while what an edit took out is being looked at again, which
    # is when nobody else holds it.
    it "lose nothing by it" do
      opened
      change(ring((["1.to_s"] * 300).join("\n    ")), 2)
      held = store
      server.instance_variable_get(:@reader).define_singleton_method(:input_ready?) { !held.suspended? }
      before = published
      server.send(:drain_settled_analyses)

      expect(published).to eq(before)
      expect(store).to be_suspended
    end
  end
end
