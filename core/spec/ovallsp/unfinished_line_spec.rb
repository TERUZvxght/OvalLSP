# frozen_string_literal: true

RSpec.describe Ovallsp::UnfinishedLine do
  # `|` is where the last edit ended.
  def finished(marked)
    offset = marked.index("|")
    document = Ovallsp::TextDocument.new(uri: "file:///a.rb", text: marked.sub("|", ""), version: 1, language_id: "ruby",
                                         last_edit_end: offset)
    described_class.finish(document).text
  end

  def body(line) = "class Order\n  def go(list)\n    #{line}\n    nil\n  end\n\n  def later = 1\nend\n"

  {
    "a condition with no `end` yet" => ["if list.|", "if list._; end"],
    "a block's call cut back to its name" => ["list.each|\n      p 1\n    end", "list.each do\n      p 1\n    end"],
    "an open argument list" => ["go(|", "go( nil)"],
    "an open string in an open argument list" => ['go("a|', 'go("a")'],
    "a name being typed after an open bracket" => ["[list.fir|", "[list.fir]"]
  }.each do |what, (line, as)|
    it "finishes #{what}" do
      expect(finished(body(line))).to eq(body(as))
    end
  end

  it "leaves alone what Ruby can read, what is broken elsewhere, and what nobody is typing in" do
    whole = body("list.|")
    broken = body("list.|").sub("def later = 1", "def later(")
    unopened = Ovallsp::TextDocument.new(uri: "file:///a.rb", text: body("if list."), version: 1, language_id: "ruby")

    expect([finished(whole), finished(broken)]).to eq([whole.sub("|", ""), broken.sub("|", "")])
    expect(described_class.finish(unopened)).to be(unopened)
  end
end
