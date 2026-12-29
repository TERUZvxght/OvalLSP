# frozen_string_literal: true

# A method that hands back an enumerator where it is given no block holds,
# for this parser, either that enumerator or what its last line is worth.
# Which of the two it is, asked of Ruby:
#
#   $ ruby -e '
#   Item = Struct.new(:name)
#   def each_item
#     return enum_for(__method__) unless block_given?
#     %w[a b].each { |name| yield Item.new(name) }
#   end
#   p each_item.select { |item| item }.map { |item| item.class }
#   '
#   # => [Item, Item]
#   # ruby 3.4.10
RSpec.describe "what an enumerator nobody has read holds" do
  def messages(source)
    stack = build_analysis_stack
    stack.method_resolver.library_state = :complete
    document = Ovallsp::TextDocument.new(uri: "file:///app.rb", text: source, version: 1, language_id: "ruby")
    stack.replace_file(Ovallsp::ParserService.new.summarize(document))
    context = stack.semantic_context(route_registry: Ovallsp::Routes::RouteRegistry.new)
    Ovallsp::Diagnostics::Engine.new.analyze(document: document, semantic_context: context).map(&:message)
  end

  store = lambda do |guard, chain|
    <<~RUBY
      class Item
        def self.load(name) = new
        def title = 1
      end
      class Store
        def each_item
          #{guard}
          %w[a b].each { |name| yield Item.load(name) }
        end
        def go = each_item.#{chain}
      end
    RUBY
  end

  ["select { |item| item }.map { |item| item.title }", "sort_by { |item| item.title }.each { |item| item.title }",
   "reject { |item| item }.first.title"].each do |chain|
    it "is not taken for the strings read to make it: #{chain}" do
      expect(messages(store.("return enum_for(__method__) unless block_given?", chain))).to eq([])
    end

    it "is those strings where there is no enumerator: #{chain}" do
      expect(messages(store.("", chain))).to include("String has no method named `title`")
    end
  end

  # The other side of it: what is known to be empty holds nothing unknown.
  it "is not doubted for a list that is written empty" do
    source = <<~RUBY
      class Full
        def names = ["a"]
      end
      class Bare
        def names = []
      end
      (rand > 0.5 ? Full.new : Bare.new).names.each { |name| name.title }
    RUBY

    expect(messages(source)).to eq(["String has no method named `title`"])
  end
end
