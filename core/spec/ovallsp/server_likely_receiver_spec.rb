# frozen_string_literal: true

# A parameter has no type written anywhere. What it most likely is decides
# what is offered after its dot and where a jump goes, and nothing that is
# asserted.
RSpec.describe Ovallsp::Server, "after a receiver nothing says the type of" do
  let(:root) { File.realpath(example_tmpdir) }
  let(:output) { StringIO.new }
  let(:server) do
    described_class.new(input: StringIO.new, output: output, logger: Ovallsp::Logger.new(io: StringIO.new),
                        workspace_root: root).tap do |server|
      server.send(:dispatch, jsonrpc: "2.0", id: 1, method: "initialize", params: { capabilities: {} })
      open_in(server, "shop.rb", <<~SHOP)
        module Shop
          class Order
            attr_reader :lines
            def total = 1
            def ship(address) = address
          end
          class OrderLine
            def quantity = 1
            def unit_price = 2
          end
          class Document
            def render = "a"
            def relative_path = "b"
          end
          class Invoice
            def settle!(on) = on
            def overdue? = true
          end
          class Letter
            def overdue? = false
          end
        end
      SHOP
    end
  end

  after { server.send(:shutdown_background_tasks) }

  def uri_of(path) = Ovallsp::UriUtil.from_path(File.join(root, path))

  def open_in(server, path, text)
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didOpen",
                           params: { textDocument: { uri: uri_of(path), text: text, version: 1, languageId: "ruby" } })
  end

  # `|` is the cursor.
  def ask(method, text)
    offset = text.index("|")
    before = text[0...offset]
    open_in(server, "main.rb", text.sub("|", ""))
    params = { textDocument: { uri: uri_of("main.rb") },
               position: { line: before.count("\n"), character: before.length - (before.rindex("\n") || -1) - 1 } }
    server.send(method, params)
  end

  def offered(text)
    offset = text.index("|")
    document_text = text.sub("|", "")
    open_in(server, "main.rb", document_text)
    document = server.instance_variable_get(:@document_store).fetch(uri: uri_of("main.rb"))
    server.send(:member_completion_items, document, document.char_offset_to_position(offset), "").map { |item| item[:label] }
  end

  {
    "the class it is named after" => ["def go(order)\n  order.|\nend\n", %w[total ship]],
    "the class the end of its name is" => ["def go(last_order)\n  last_order.|\nend\n", %w[total ship]],
    "the longest such class" => ["def go(order_line)\n  order_line.|\nend\n", %w[quantity unit_price]],
    "a list of them, for a plural" => ["def go(orders)\n  orders.|\nend\n", %w[each map first]],
    "one of them, inside its block" => ["def go(orders)\n  orders.each { |order| order.| }\nend\n".sub("{ |order|", "{ _1; order = _1;"), %w[total ship]],
    "what it answers in turn" => ["def go(order)\n  order.total.|\nend\n", %w[times succ]],
    "a String, by an everyday name" => ["def go(text)\n  text.|\nend\n", %w[upcase gsub]],
    "a Hash, for options that default to nil" => ["def go(options = nil)\n  options.|\nend\n", %w[fetch key?]],
    "the only class with what is called on it" => ["def go(thing)\n  thing.settle!(1)\n  thing.|\nend\n", %w[settle! overdue?]],
    "a class whose name it shortens" => ["def go(doc)\n  doc.render\n  doc.|\nend\n", %w[relative_path]],
    "what an instance variable was given" => ["class Desk\n  def initialize(order)\n    @order = order\n  end\n  def go\n    @order.|\n  end\nend\n", %w[total ship]],
    "what every object has, where nothing fits" => ["def go(zork)\n  zork.|\nend\n", %w[nil? is_a? respond_to?]]
  }.each do |what, (text, names)|
    it "offers #{what}" do
      expect(offered(text)).to include(*names)
    end
  end

  it "does not take a name for a class that lacks what is called on it" do
    expect(offered("def go(order)\n  order.upcase\n  order.gsub(1, 2)\n  order.|\nend\n")).to include("downcase").and(not_include("ship"))
  end

  it "offers what a type that is known has, and guesses nothing" do
    expect(offered("def go\n  order = 'a'\n  order.|\nend\n")).to include("upcase").and(not_include("ship"))
  end

  def not_include(...) = RSpec::Matchers::AliasedNegatedMatcher.new(include(...), ->(text) { "not #{text}" })

  it "jumps to the method of what it most likely is" do
    expect(ask(:definition_result, "def go(order)\n  order.to|tal\nend\n")).to contain_exactly(include(uri: uri_of("shop.rb"), range: include(start: include(line: 3))))
  end

  it "jumps to whatever has a method of that name, where nothing fits" do
    lines = ask(:definition_result, "def go(zork, other)\n  zork.over|due?\n  zork.nowhere\nend\n").map { |found| found[:range][:start][:line] }

    expect(lines).to contain_exactly(16, 19)
  end

  it "does not, where what it is is known and has none" do
    expect(ask(:definition_result, "def go\n  zork = 1\n  zork.over|due?\nend\n")).to eq([])
  end

  it "reports nothing on the strength of it" do
    open_in(server, "main.rb", "def go(order, text)\n  order.totle\n  text.upcsae\n  order.ship\nend\n")
    document = server.instance_variable_get(:@document_store).fetch(uri: uri_of("main.rb"))

    expect(server.send(:workspace_findings_for, document).first.first).to eq([])
    expect(server.instance_variable_get(:@query_service).type_at(document, { line: 1, character: 6 })).to eq(Ovallsp::Types::UNKNOWN)
  end

  it "guesses again once the class it guessed has changed" do
    expect(offered("def go(order)\n  order.|\nend\n")).to include("ship")
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didChange",
                           params: { textDocument: { uri: uri_of("shop.rb"), version: 3 },
                                     contentChanges: [{ text: "class Order\n  def cancel = 1\nend\n" }] })

    expect(offered("def go(order)\n  order.|\nend\n")).to include("cancel").and(not_include("ship"))
  end

  # An editor sends what was typed, and the line it was typed in is
  # finished before it is read: what that adds is nobody's method.
  it "goes by the name alone while the first call on it is being typed" do
    open_in(server, "main.rb", "class Desk\n  def go(order)\n    order\n  end\nend\n")
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didChange",
                           params: { textDocument: { uri: uri_of("main.rb"), version: 2 },
                                     contentChanges: [{ range: { start: { line: 2, character: 9 }, end: { line: 2, character: 9 } }, text: "." }] })
    found = server.send(:completion_result, textDocument: { uri: uri_of("main.rb") }, position: { line: 2, character: 10 })

    expect(found[:items].map { |item| item[:label] }).to include("total", "lines")
  end
end
