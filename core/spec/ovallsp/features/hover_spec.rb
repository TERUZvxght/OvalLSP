# frozen_string_literal: true

RSpec.describe "Hover", :cursor do
  def hover(source)
    server.instance_variable_set(:@markdown_hover, true)
    result = request(:hover_result, source)
    result && result[:contents]
  end

  def code(source) = hover(source)[:value][/\A```ruby\n(.*?)\n```/m, 1]

  {
    "a local variable" => ["item = Shop::Cart.new.find_item('a')\nit|>em\n", "item: Shop::Item | nil"],
    "a parameter with a default" => ["def go(times: 2)\n  tim|>es\nend\n", "times: Integer"],
    "a parameter where it is declared" => ["def go(ti|>mes: 2)\nend\n", "times: Integer"],
    "an instance variable" => ["class T\n  def initialize = @c = Shop::Cart.new\n  def go = @|>c\nend\n", "@c: Shop::Cart"],
    "a method being defined" => ["class T\n  def g|>o(a, b: 1) = \"x\"\nend\n", "go(a, b: 1) -> String"],
    "a call" => ["Shop::Item.new('a').lab|>el\n", "label() -> String"],
    "a class with a parent" => ["class B\nend\nclass T < B\nend\nT|>\n", "class T < B"],
    "a module" => ["Sho|>p::Cart\n", "module Shop"],
    "a constant" => ["Shop::Cart::LIM|>IT\n", "Shop::Cart::LIMIT: Integer"],
    "a method given as a block" => ["[Shop::Item.new('a')].map(&:lab|>el)\n", "label()"]
  }.each do |description, (source, text)|
    it "describes #{description}" do
      expect(code(source)).to eq(text)
    end
  end

  it "says what a signature with a variable in it came to" do
    expect(code("[1].fir|>st\n").lines.map(&:chomp)).to include("first() -> Integer", "# => Integer")
  end

  it "shows what its author wrote, and a link to where" do
    value = hover("class T\n  # Says hello.\n  def go = 1\n  def z = g|>o\nend\n")[:value]

    expect(value).to include("Says hello.", "[main.rb:3](file:///main.rb#L3)")
  end

  it "leaves out what the documentation tools wrote for themselves" do
    expect(hover("'a'.cen|>ter(3)\n")[:value]).not_to match(/<!--|rdoc-ref/)
  end

  it "answers text to a client that shows no markdown" do
    server.instance_variable_set(:@markdown_hover, false)

    expect(request(:hover_result, "x = 1\nx|>\n")).to eq(contents: { kind: "plaintext", value: "Integer" })
  end

  it "says nothing about a name nothing is known of" do
    expect(hover("def go(a)\n  a|>\nend\n")).to be_nil
  end
end
