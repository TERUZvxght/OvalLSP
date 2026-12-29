# frozen_string_literal: true

# `String.include(Module.new { def byteindex(...) = ... })`: a module
# nothing names, whose methods are written out where it is mixed in. What
# they are added to, asked of Ruby:
#
#   $ ruby -e '
#   class Word; def own = 1; end
#   Word.include(Module.new { def added(count) = count })
#   Word.prepend(Module.new { def ahead = 1 })
#   Word.extend(Module.new { def made = new })
#   class Word; prepend(Module.new { def inside = own }); end
#   w = Word.new
#   p [w.added(1), w.ahead, w.inside, Word.made.class]
#   p [w.respond_to?(:made), Word.respond_to?(:added)]
#   '
#   # => [1, 1, 1, Word]
#   #    [false, false]
#   # ruby 3.4.10
RSpec.describe "a module with no name, mixed in" do
  def messages(source, gem: "")
    stack = build_analysis_stack
    stack.method_resolver.library_state = :complete
    documents = { "/gems/part-1.0/lib/part.rb" => gem, "/app.rb" => source }.map do |path, text|
      Ovallsp::TextDocument.new(uri: "file://#{path}", text: text, version: 1, language_id: "ruby")
    end
    library, application = documents.map { |document| Ovallsp::ParserService.new.summarize(document) }
    stack.replace_file(library.with(source: :library))
    stack.replace_file(application)
    context = stack.semantic_context(route_registry: Ovallsp::Routes::RouteRegistry.new)
    Ovallsp::Diagnostics::Engine.new.analyze(document: documents.last, semantic_context: context).map(&:message)
  end

  word = "class Word\n  def own = 1\nend\n"
  missing = ->(name) { "Word has no method named `#{name}`" }

  {
    "include" => "Word.include(Module.new { def added = own })",
    "prepend, with do" => "Word.prepend(Module.new do\n  def added = own\nend)",
    "send" => "Word.send(:include, Module.new { def added = own })",
    "include in the class" => "class Word\n  include(Module.new { def added = own })\nend",
    "prepend in the class" => "class Word\n  prepend(Module.new { def added = own })\nend"
  }.each do |way, code|
    it "reads what #{way} adds to the instances" do
      expect(messages("Word.new.added\nWord.new.aded\n", gem: "#{word}#{code}\n")).to eq([missing.("aded")])
    end
  end

  {
    "extend" => "Word.extend(Module.new { def added = new.own })",
    "extend in the class" => "class Word\n  extend(Module.new { def added = new.own })\nend",
    "include in the singleton class" => "class Word\n  class << self\n    include(Module.new { def added = new.own })\n  end\nend"
  }.each do |way, code|
    it "reads what #{way} adds to the class" do
      expect(messages("Word.added\nWord.aded\nWord.new.aded\n", gem: "#{word}#{code}\n"))
        .to eq([missing.("aded"), missing.("aded")])
    end
  end

  # The control: whatever else a block holds may define what it does not say.
  {
    "a computed method" => "def added = 1\n  NAMES.each { |name| define_method(name) { 1 } }",
    "a macro" => "def added = 1\n  attr_atomic :aded",
    "a hook" => "def self.included(base) = base.class_eval(CODE)",
    "a rescue" => "def added = 1\nrescue NameError\n  eval CODE"
  }.each do |held, body|
    it "says nothing of the class where the block holds #{held}" do
      %w[include prepend].each do |relation|
        expect(messages("Word.new.aded\n", gem: "#{word}Word.#{relation}(Module.new do\n  #{body}\nend)\n")).to eq([])
        expect(messages("Word.new.aded\n", gem: "#{word}class Word\n  #{relation}(Module.new do\n  #{body}\nend)\nend\n")).to eq([])
      end
    end
  end

  # An included module comes after the class, a prepended one before it.
  it "does not count arguments by a method the class has its own of" do
    own = "class Word\n  def both(first, second) = 1\nend\n"

    expect(messages("Word.new.both(1, 2)\n", gem: "#{own}Word.include(Module.new { def both = 0 })\n")).to eq([])
    expect(messages("Word.new.both\n", gem: "#{own}Word.prepend(Module.new { def both = 0 })\n")).to eq([])
  end

  # `"".method(:byteindex).owner` is String on Ruby 3.4.10, with prism's
  # `String.include(Module.new { def byteindex ... })` loaded or not.
  describe "into a class of Ruby's own" do
    def added(code)
      document = Ovallsp::TextDocument.new(uri: "file:///part.rb", text: code, version: 1, language_id: "ruby")
      summary = Ovallsp::ParserService.new.summarize(document)
      [summary.declarations.map { |declaration| declaration.symbol_id.name }, summary.open_surface_owners]
    end

    it "leaves Ruby's method where an included one comes after it" do
      expect(added("String.include(Module.new { def upcase = 1 })")).to eq([[], []])
      expect(added("String.extend(Module.new { def new = 1 })")).to eq([[], []])
      expect(added("String.include(Module.new { def shout = 1 })")).to eq([["shout"], []])
    end

    it "takes the one put before it" do
      expect(added("String.prepend(Module.new { def upcase = 1 })")).to eq([["upcase"], []])
    end
  end
end
