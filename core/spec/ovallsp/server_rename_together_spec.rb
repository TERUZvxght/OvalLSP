# frozen_string_literal: true

require "open3"
require "rbconfig"

# Renaming whatever a name is spelled as, and finding it there: driven
# through the server, over files on disk.
RSpec.describe Ovallsp::Server, "renaming a name wherever it is written" do
  let(:root) { File.realpath(example_tmpdir) }
  let(:output) { StringIO.new }
  let(:log) { StringIO.new }
  let(:capabilities) { { workspace: { workspaceEdit: { documentChanges: true, resourceOperations: %w[create rename] } } } }
  let(:server) do
    described_class.new(input: StringIO.new, output: output, logger: Ovallsp::Logger.new(io: log),
                        workspace_root: root).tap do |server|
      server.send(:dispatch, jsonrpc: "2.0", id: 1, method: "initialize", params: { capabilities: capabilities })
    end
  end

  # What still reads in the background writes to nothing that is gone.
  after { server.send(:shutdown_background_tasks) }

  def uri_of(path) = Ovallsp::UriUtil.from_path(File.join(root, path))

  def open_file(path, text)
    FileUtils.mkdir_p(File.dirname(File.join(root, path)))
    File.write(File.join(root, path), text)
    notify("textDocument/didOpen", textDocument: { uri: uri_of(path), text: text, version: 1,
                                                   languageId: path.end_with?(".erb") ? "erb" : "ruby" })
  end

  def notify(method, params) = server.send(:dispatch, jsonrpc: "2.0", method: method, params: params)

  # The answer to the request, and what was shown to the user meanwhile.
  def ask(method, path, text, at, **rest)
    line = text.lines.index { |written| written.include?(at) }
    position = { line: line, character: text.lines[line].index(at) }
    output.truncate(0)
    output.rewind
    server.send(:dispatch, jsonrpc: "2.0", id: 9, method: method, params: { textDocument: { uri: uri_of(path) }, position: position, **rest })
    messages = sent
    [messages.find { |message| message[:id] == 9 }, messages.filter_map { |message| message.dig(:params, :message) }]
  end

  def sent
    output.rewind
    reader = Ovallsp::IO::FramedReader.new(output)
    messages = []
    loop { messages << reader.read_message }
  rescue Ovallsp::IO::FramedReader::EOF
    messages
  end

  def rename(path, text, at, to) = ask("textDocument/rename", path, text, at, newName: to)

  def applied(answer, path, text)
    lines = text.lines
    edits = answer[:result].dig(:changes, uri_of(path).to_sym) || []
    edits.sort_by { |edit| edit[:range][:start].values_at(:line, :character) }.reverse_each do |edit|
      from, to = edit[:range].values_at(:start, :end)
      lines[from[:line]][from[:character]...to[:character]] = edit[:newText]
    end
    lines.join
  end

  def run(program)
    printed, status = Open3.capture2e(RbConfig.ruby, "--disable-gems", "-W0", "-", stdin_data: program)
    expect(status).to be_success, printed
    printed
  end

  # What it prints is every one of its own methods having been reached.
  PROGRAM = <<~'RUBY'
    class Hooks
      def self.before(*names, if: nil, **rest) = (@hooks ||= []).push([names, binding.local_variable_get(:if), rest])
      def self.hooks = @hooks || []
    end
    class Post < Hooks
      LIMIT = 3
      attr_accessor :title
      before :load_post, if: :ready?
      before :audit, if: :ready?, only: %i[show]
      def initialize(title)
        @title = title
      end
      def go
        self.class.hooks.map { |names, on, _| send(on) && names.map { |name| send(name) } }
      end
      def ready? = true
      def audit = "checks #{title} #{self.title}"
      alias checked audit
      alias_method :verified, :audit
      def as_hash(label) = { title: } .merge(label: label)
      def describe(caption) = "#{caption}: #{title} of #{LIMIT}"
      def shout = method(:audit).call.upcase
      private
      def load_post = "load"
      private :audit
      private_constant :LIMIT
    end
    class Draft < Post
      def audit = super + "!"
      def title = "draft " + @title
    end
    module Words
      SEPARATOR = "-"
      module_function
      def joined(*words) = words.join(SEPARATOR)
      def shown(words) = joined(*words)
    end
    class Post
      include Words
      WIDTH = 9
      def words = joined(title, self.class::WIDTH, self.class.const_get(:WIDTH))
    end
    post = Post.new("a")
    class Letter
      def initialize(to:, from: to) = @to = [to, from]
      def self.for(name, to: "x") = new(to: name, from: to)
      def sent(at:, by: at) = { at:, by:, "at" => at, all: @to }
      def again(at) = sent(at:)
      def recur(at) = sent(at:, by: sent(at: 1))
    end
    def reads(hash)
      case hash
      in { size:, kind: Symbol => kind } if size then { size:, kind: }
      in { size: nil => size } then [size]
      in size then [size]
      end
    end
    p reads({ size: 1, kind: :a }), reads({ size: nil }), reads(nil)
    class Note < Letter
      def initialize(to:) = super
      def sent(at:, **rest) = super(at: at, **rest).merge(at:)
    end
    p Letter.for(1).sent(at: 2).values, Letter.new(to: 3).again(4).values, Note.new(to: 5).sent(:at => 6).values
    p Letter.new(to: 7).recur(8).values, Note.new(to: 9).public_send(:sent, at: 1).values, Letter.for(1, to: 2).again(1).values
    p Words.joined(1, 2), Words.shown([3]), post.words
    post.title += "b"
    post.title ||= "c"
    post.title, other = "d", 1
    p post.go, post.checked, post.verified, post.as_hash(1).values, post.describe("x"), post.shout
    p [post, Draft.new("e")].map(&:title), Draft.new("f").go
  RUBY

  {
    "attr_accessor :title" => ["title", "caption"], "@title = title" => ["@title", "@heading"],
    "def audit = \"" => ["audit", "check"], "load_post, if" => ["load_post", "fetch"], "def ready?" => ["ready?", "able?"],
    "LIMIT = 3" => %w[LIMIT MOST], "class Post" => %w[Post Entry], ":audit).call" => ["audit", "check"],
    "def joined" => %w[joined linked], "Words\n  SEP" => %w[Words Terms], "at:, by: at) =" => %w[at time], "to:, from:" => %w[to toward], "from: to) = @" => %w[from sender],
    "to: \"x\")" => %w[to other], "at: 2)" => %w[at time], "size:, kind" => %w[size width], "size then" => %w[size width], "SEPARATOR = " => %w[SEPARATOR DASH],
    "WIDTH = 9" => %w[WIDTH SIZE]
  }.each do |place, (name, new_name)|
    it "leaves a program doing what it did when `#{name}` is renamed at `#{place}`" do
      open_file("main.rb", PROGRAM)
      at = PROGRAM[PROGRAM.index(place)..]
      answer, = rename("main.rb", PROGRAM, at.lines.first[at.index(name)..], new_name)

      expect(answer[:error]).to be_nil
      changed = applied(answer, "main.rb", PROGRAM)
      expect(changed).not_to match(/(?<![@\w])#{Regexp.escape(name)}(?![\w:]| ?\})/) if %w[audit load_post ready? LIMIT Post].include?(name)
      expect(run(changed)).to eq(run(PROGRAM))
    end
  end

  it "finds the places a method is named as well as called, and where it is declared" do
    open_file("main.rb", PROGRAM)
    found = lambda do |declared|
      answer, = ask("textDocument/references", "main.rb", PROGRAM, "audit = \"", context: { includeDeclaration: declared })
      answer[:result].map { |place| PROGRAM.lines[place[:range][:start][:line]].strip }
    end
    used = ["before :audit, if: :ready?, only: %i[show]", "alias checked audit", "alias_method :verified, :audit",
            "def shout = method(:audit).call.upcase", "private :audit",
            "p post.go, post.checked, post.verified, post.as_hash(1).values, post.describe(\"x\"), post.shout", "def audit = super + \"!\""]

    expect(found.call(false)).to match_array(used + used.grep(/checked, /))
    expect(found.call(true)).to match_array(used + used.grep(/checked, /) + ["def audit = \"checks \#{title} \#{self.title}\""])
  end

  it "finds what a `def` is on the module and on what includes it, and an accessor's writes" do
    source = "module U\n  module_function\n  def go = 1\nend\nclass A\n  include U\n  attr_accessor :size\n  def m = go + U.go + size\nend\nA.new.size = 2\n"
    open_file("a.rb", source)
    lines = ->(at) { ask("textDocument/references", "a.rb", source, at).first[:result].map { |place| place[:range][:start][:line] } }

    expect(lines.call("go = 1")).to eq([7, 7])
    expect(lines.call("size")).to contain_exactly(7, 9)
  end

  it "says where a constant is read from a class nothing here names" do
    source = "class A\n  LIMIT = 1\nend\ndef go(thing) = thing.class::LIMIT\n"
    open_file("a.rb", source)

    expect(rename("a.rb", source, "LIMIT", "MOST").last).to contain_exactly(include("a.rb:4"))
  end

  it "finds a keyword parameter in its method and in the calls, and says which calls it left" do
    source = "class A\n  def go(name:) = name\n  def on(name) = go(name:)\nend\nA.new.go(name: 1)\ndef x(a) = a.go(name: 1)\n"
    open_file("a.rb", source)
    found = ask("textDocument/references", "a.rb", source, "name:) = name").first[:result]
    answer, shown = rename("a.rb", source, "name:) = name", "label")

    expect(found.map { |place| place[:range][:start].values }).to contain_exactly([1, 9], [1, 18], [2, 20], [4, 9])
    expect(applied(answer, "a.rb", source)).to eq(
      "class A\n  def go(label:) = label\n  def on(name) = go(label: name)\nend\nA.new.go(label: 1)\ndef x(a) = a.go(name: 1)\n"
    )
    expect(shown).to contain_exactly(include("a.rb:6"))
  end

  it "renames a controller's instance variable in its own templates" do
    controller = "class PostsController < ApplicationController\n  def show\n    @post = Post.new\n  end\nend\n"
    view = "<h1><%= @post.title %></h1>\n"
    layout = "<%= @post %>\n"
    open_file("app/controllers/application_controller.rb", "class ApplicationController < ActionController::Base\nend\n")
    open_file("app/controllers/posts_controller.rb", controller)
    open_file("app/views/posts/show.html.erb", view)
    open_file("app/views/layouts/application.html.erb", layout)

    [["app/controllers/posts_controller.rb", controller], ["app/views/posts/show.html.erb", view]].each do |path, text|
      answer, shown = rename(path, text, "@post", "@entry")
      expect(applied(answer, "app/controllers/posts_controller.rb", controller)).to eq(controller.sub("@post", "@entry"))
      expect(applied(answer, "app/views/posts/show.html.erb", view)).to eq(view.sub("@post", "@entry"))
      expect(shown.join).to include("application.html.erb:1")
    end
    expect(rename("app/views/layouts/application.html.erb", layout, "@post", "@entry").first.dig(:error, :message)).to include("@post")
  end

  it "moves the file, and the directory, an autoloaded class is found by" do
    item = "module Shop\n  class LineItem\n  end\nend\n"
    open_file("app/models/shop/line_item.rb", item)
    open_file("app/models/shop/line_item/note.rb", "class Shop::LineItem::Note\nend\n")
    open_file("lib/line_item.rb", "class Other\nend\n")
    answer, = rename("app/models/shop/line_item.rb", item, "LineItem", "OrderRow")
    changes = answer[:result][:documentChanges]

    expect(changes.filter_map { |change| change[:textDocument]&.fetch(:uri) })
      .to contain_exactly(uri_of("app/models/shop/line_item.rb"), uri_of("app/models/shop/line_item/note.rb"))
    expect(changes.last(2)).to eq(
      [%w[line_item.rb order_row.rb], %w[line_item order_row]].map do |from, to|
        { kind: "rename", oldUri: uri_of("app/models/shop/#{from}"), newUri: uri_of("app/models/shop/#{to}") }
      end
    )
  end

  it "moves the directory of a namespace that has no file" do
    item = "module Shop\n  class Item\n  end\nend\n"
    open_file("app/models/shop/item.rb", item)
    open_file("app/services/shop/cart.rb", "module Shop\n  class Cart\n  end\nend\n")
    open_file("app/models/shop.txt", "")
    moved = rename("app/models/shop/item.rb", item, "Shop", "Store").first[:result][:documentChanges].last(2)

    expect(moved).to match_array(%w[models services].map do |kind|
      { kind: "rename", oldUri: uri_of("app/#{kind}/shop"), newUri: uri_of("app/#{kind}/store") }
    end)
  end

  it "does not move a class onto a file that is there" do
    open_file("app/models/item.rb", "class Item\nend\n")
    open_file("app/models/row.rb", "Row = 1\n")

    expect(rename("app/models/item.rb", "class Item\nend\n", "Item", "Row").first.dig(:error, :message)).to include("row.rb")
  end

  it "only edits for a client that cannot move files, and where nothing is autoloaded" do
    open_file("lib/item.rb", "class Item\nend\n")
    expect(rename("lib/item.rb", "class Item\nend\n", "Item", "Row").first[:result].keys).to eq([:changes])
  end

  it "says why it will not, where the user is asked for the name" do
    source = "class A\n  def go = 1\n  alias run go\n  def m = run\nend\n"
    open_file("a.rb", source)
    answer, = ask("textDocument/prepareRename", "a.rb", source.sub("alias run", "alias xxx"), "run")

    expect(answer[:error]).to include(code: -32803, message: include("`run`", "`go`"))
  end

  it "says where a method's name is given to one that may send it" do
    source = "class A\n  def go = apply(:step)\n  def step = 1\n  def apply(rule) = __send__(rule)\nend\nclass B\n  def go = apply(:step)\nend\n"
    open_file("a.rb", source)

    expect(rename("a.rb", source, "step = 1", "walk").last).to contain_exactly(include("1 use", "a.rb:2"))
  end

  it "does not rename what Ruby or a module of its own calls by name" do
    source = "class A\n  include Enumerable\n  def each = yield(1)\n  def to_path = \"x\"\nend\n"
    open_file("a.rb", source)

    [["each", "visit"], ["to_path", "path"]].each do |name, other|
      expect(rename("a.rb", source, "#{name} =", other).first.dig(:error, :message)).to include("Ruby calls `#{name}`")
    end
  end

  it "offers the name of a shorthand without its colon" do
    source = "case {}\nin { size: }\n  size\nend\n"
    open_file("a.rb", source)
    offered = ask("textDocument/prepareRename", "a.rb", source, "size: }").first[:result]

    expect(offered).to eq(range: { start: { line: 1, character: 5 }, end: { line: 1, character: 9 } }, placeholder: "size")
  end

  it "says how many places it left" do
    source = "class Order\n  def total = 1\nend\nOrder.new.total\ndef go(thing) = thing.total\n"
    open_file("a.rb", source)
    _, shown = rename("a.rb", source, "total", "sum")

    expect(shown).to contain_exactly(include("1 use", "a.rb:5"))
  end
end
