# frozen_string_literal: true

RSpec.describe Ovallsp::Features::BlockEnd do
  # `|>` is where the cursor is once the line has been broken.
  def typed(source)
    before, after = source.split("|>")
    text = before + after.to_s
    edit = described_class.edit(text, before.count("\n")) or return nil

    lines = text.lines
    at = edit[:range][:start]
    offset = lines.first(at[:line]).join.length + at[:character]
    text.dup.insert(offset, edit[:newText])
  end

  {
    "a method at the end of a file" => ["def go\n  |>", "def go\n  \nend"],
    "a method inside a class" => ["class A\n  def go\n    |>\nend\n", "class A\n  def go\n    \n  end\nend\n"],
    "a block" => ["[1].each do |x|\n  |>\n\nputs 1\n", "[1].each do |x|\n  \nend\n\nputs 1\n"],
    "an assigned condition" => ["  x = if a\n  |>\n", "  x = if a\n  \n  end\n"]
  }.each do |description, (source, result)|
    it "closes #{description}" do
      expect(typed(source)).to eq(result)
    end
  end

  {
    "what is closed already" => "def go\n  |>\nend\n",
    "a modifier" => "return if a\n|>\n",
    "a method written in one line" => "def go = 1\n|>\n",
    "a word in a string" => "x = \"if\"\n|>\n",
    "a branch" => "if a\n  1\nelse\n  |>\nend\n",
    "a comment" => "# def go\n|>\n",
    "the first line" => "|>\n"
  }.each do |description, source|
    it "leaves #{description}" do
      expect(typed(source)).to be_nil
    end
  end
end
