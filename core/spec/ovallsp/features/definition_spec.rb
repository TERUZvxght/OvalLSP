# frozen_string_literal: true

require "tmpdir"

# Go to definition on each kind of thing a cursor can be on.
RSpec.describe "Go to definition", :cursor do
  def definition(source, **) = places(request(:definition_result, source, **))

  {
    "a local variable" => ["def go\n  foo = 1\n  foo = 2\n  fo|>o\nend\n", 2],
    "a parameter" => ["def go(foo)\n  1\n  fo|>o\nend\n", 1],
    "a keyword parameter" => ["def go(foo:, bar: 1)\n  ba|>r\nend\n", 1],
    "a block's parameter" => ["[1].each do |x|\n  x|>\nend\n", 1],
    "a variable from outside the block" => ["a = 1\n\n[1].each { |x| a|> }\n", 1],
    "an instance variable" => ["class T\n  def initialize\n    @a = 1\n  end\n\n  def go = @|>a\nend\n", 3],
    "a constant that is a value" => ["class T\n  LIMIT = 1\n  def go = LI|>MIT\nend\n", 2],
    "a method named by a symbol" => ["class T\n  def self.before(*) = 1\n  before :au|>th\n  def auth = 1\nend\n", 4],
    "the method super calls" => ["class B\n  def v = 1\nend\nclass T < B\n  def v = sup|>er\nend\n", 2]
  }.each do |description, (source, line)|
    it "finds #{description}" do
      expect(definition(source)).to eq(["main.rb:#{line}"])
    end
  end

  {
    "a class" => ["Shop::Ite|>m\n", "class Item"],
    "the namespace in front of one" => ["Sho|>p::Item\n", "module Shop"],
    "a constant inside a class" => ["Shop::Cart::LIM|>IT\n", "LIMIT ="],
    "a method" => ["Shop::Cart.new.tot|>al\n", "def total"],
    "a method after a safe navigation" => ["i = Shop::Cart.new.find_item('a')\ni&.lab|>el\n", "def label"],
    "a method on a line of its own" => ["Shop::Item.new('a')\n  .lab|>el\n", "def label"],
    "a method given as a block" => ["[Shop::Item.new('a')].map(&:lab|>el)\n", "def label"],
    "what new calls" => ["Shop::Item.ne|>w('a')\n", "def initialize(name"],
    "an attribute" => ["Shop::Item.new('a').na|>me\n", "attr_reader :name"]
  }.each do |description, (source, line)|
    it "finds #{description}" do
      expect(definition(source)).to eq([shop_line(line)])
    end
  end

  it "finds an instance variable another file of the class assigns" do
    expect(definition("class Shop::Cart\n  def more = @cou|>nt\nend\n")).to eq([shop_line("@count = 0")])
  end

  it "keeps a class's variables apart from its instances'" do
    source = "class T\n  @a = 1\n  def set = @a = 2\n  def self.go = @|>a\nend\n"

    expect(definition(source)).to eq(["main.rb:2"])
  end

  it "finds a core class in its signature" do
    expect(definition("Stri|>ng.new\n")).to include(a_string_starting_with("string.rbs"))
  end

  it "prefers the constant Ruby would find over one that only shares its name" do
    source = "module Other\n  class Item\n  end\n\n  It|>em\nend\n"

    expect(definition(source)).to eq(["main.rb:2"])
  end

  describe "a name of a file" do
    around { |example| Dir.mktmpdir { |root| @root = File.realpath(root) and example.run } }

    def write(path, text = "")
      File.join(@root, path).tap do |file|
        FileUtils.mkdir_p(File.dirname(file))
        File.write(file, text)
      end
    end

    before { server.instance_variable_set(:@workspace_root, @root) }

    it "opens what require_relative loads" do
      write("lib/one.rb")
      from = Ovallsp::UriUtil.from_path(File.join(@root, "lib/two.rb"))

      expect(definition("require_relative 'on|>e'\n", uri: from)).to eq(["one.rb:1"])
    end

    it "opens what require loads from the workspace" do
      write("lib/deep/one.rb")

      expect(definition("require 'deep/on|>e'\n")).to eq(["one.rb:1"])
    end

    it "opens the partial a view renders" do
      write("app/views/posts/_form.html.erb")
      view = Ovallsp::UriUtil.from_path(write("app/views/posts/edit.html.erb"))

      expect(definition("<%= render 'fo|>rm' %>\n", uri: view)).to eq(["_form.html.erb:1"])
    end

    it "opens the template an action renders by name" do
      write("app/views/posts/edit.html.erb")
      controller = Ovallsp::UriUtil.from_path(write("app/controllers/posts_controller.rb"))
      source = "class PostsController\n  def update\n    render :ed|>it\n  end\nend\n"

      expect(definition(source, uri: controller)).to eq(["edit.html.erb:1"])
    end

    it "finds what the controller assigned, from the view" do
      controller = Ovallsp::UriUtil.from_path(write("app/controllers/posts_controller.rb"))
      open_file(server, controller, "class PostsController\n  def show\n    @post = 1\n  end\nend\n")
      view = Ovallsp::UriUtil.from_path(write("app/views/posts/show.html.erb"))

      expect(definition("<%= @po|>st %>\n", uri: view)).to eq(["posts_controller.rb:3"])
    end
  end

  it "finds the class an association names" do
    source = "class LineItem\nend\nclass Order\n  has_many :line_it|>ems\nend\n"

    expect(definition(source)).to eq(["main.rb:1"])
  end

  it "finds the class an association is told" do
    source = "class LineItem\nend\nclass Order\n  has_many :it|>ems, class_name: \"LineItem\"\nend\n"

    expect(definition(source)).to eq(["main.rb:1"])
  end
end
