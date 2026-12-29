# frozen_string_literal: true

# Every literal types the same on its own line and as the last line of a
# method. The two are read by one evaluator now; there used to be two, and
# a literal added to one and not the other typed correctly on one line and
# lost its type on the next. Driven from the table, so a new row is
# checked without anybody remembering to.
RSpec.describe Ovallsp::Types::LiteralTypes do
  SOURCE_FOR_TYPE = {
    "Integer" => "1",
    "Float" => "1.5",
    "Rational" => "3r",
    "String" => '"s"',
    "Complex" => "2i",
    "Symbol" => ":sym",
    "Range" => "(1..5)",
    "Regexp" => "/abc/",
    "Proc" => "->(n) { n }",
    "Boolean" => "true"
  }.freeze

  let(:workspace_index) { Ovallsp::WorkspaceIndex.new }
  # One stack, assembled where the server assembles its own (042's D8).
  let(:stack) { build_analysis_stack(workspace_index: workspace_index) }
  let(:analyzer) { stack.method_analyzer }
  let(:hierarchy_index) { stack.hierarchy_index }
  let(:method_resolver) { stack.method_resolver }
  let(:summary_store) { Ovallsp::Semantic::MethodSummaryStore.new }

  def document(text) = Ovallsp::TextDocument.new(uri: "file:///l.rb", text: text, version: 1, language_id: "ruby")

  def expression_type(source)
    stack.local_inferencer.infer_at(document("x = #{source}\n"), { line: 0, character: 1 }).to_s
  end

  def return_type(source)
    summary = Ovallsp::ParserService.new.summarize(document("class Shapes\n  def build\n    #{source}\n  end\nend\n"))
    workspace_index.replace_file(summary)
    hierarchy_index.replace_file(summary)
    symbol = Ovallsp::Index::SymbolId.new(kind: :instance_method, owner: "::Shapes", name: "build", discriminator: nil)
    analyzer.summarize(symbol_id: symbol).return_type.to_s
  end

  it "names a source for every type in the table, so the check cannot silently skip one" do
    expect(described_class.table.values.map(&:to_s).uniq.sort).to eq(SOURCE_FOR_TYPE.keys.sort)
  end

  SOURCE_FOR_TYPE.each do |name, source|
    it "answers #{name} for `#{source}` as an expression and as a method's return type" do
      type = name == "Range" ? "Range[Integer]" : name

      expect(expression_type(source)).to eq(type)
      expect(return_type(source)).to eq(type)
    end
  end

  # Operators rather than literals, so not in the table.
  {
    "a negation" => ["!true", "Boolean"],
    "an `||` default" => ['nil || "anonymous"', "String"],
    # An instance is always truthy, so `||` never reaches its right side --
    # the mirror of the `&&` rule below, which this was missing.
    "an `||` on an always-truthy left" => ["User.new || Company.new", "User"],
    # `a && b` yields `a` only when `a` is *falsy*, so an instance --
    # always truthy -- drops out and the answer is the right-hand side.
    # Written as a plain union first, which claimed `"str" && 5` could be
    # a String.
    "an `&&` on an always-truthy left" => ["User.new && Company.new", "Company"],
    "an `&&` on a left that might be nil" => ["ENV[\"HOME\"] && \"x\"", "String | nil"],
    # A falsy `Boolean` is `false`, not `nil`. `true && false` was
    # answered `Boolean | nil` and `true && 5` `Integer | nil` -- neither
    # of which the expression can be.
    "an `&&` on a Boolean left" => ["true && 5", "Boolean | Integer"]
  }.each do |description, (source, expected)|
    it "answers the same for #{description} as an expression and as a method's return type" do
      expect(expression_type(source)).to eq(expected)
      expect(return_type(source)).to eq(expected)
    end
  end
end
