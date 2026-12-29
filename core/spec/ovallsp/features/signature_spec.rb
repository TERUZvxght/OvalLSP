# frozen_string_literal: true

require_relative "../../support/cursor_requests"

RSpec.describe "the signature of the call being written", :cursor do
  CALLED = "class Link\n  def draw(text, url, target: nil) = 1\n  def go\n    LINE\n  end\nend\n"

  # The label, and the parameter marked in it.
  def signature_in(line, source: CALLED)
    found = request(:signature_help_result, source.sub("LINE") { line })
    signature = found[:signatures][found[:activeSignature] || 0] or return nil

    label = signature.dig(:parameters, found[:activeParameter], :label) if found[:activeParameter]
    [signature[:label], label.is_a?(Array) ? signature[:label][label[0]...label[1]] : label]
  end

  it "is shown for a call without parentheses" do
    expect(signature_in("draw 'a'|>")).to eq(["draw(text, url, target: nil)", "text"])
    expect(signature_in("draw 'a', |>")).to eq(["draw(text, url, target: nil)", "url"])
    expect(signature_in("draw 'a', 'b', target: |>")).to eq(["draw(text, url, target: nil)", "target: nil"])
  end

  it "is the innermost call's" do
    expect(signature_in("puts draw('a', |>)")&.last).to eq("url")
    expect(signature_in("draw 'a', [1].first(|>)")&.first).to start_with("first(")
    expect(signature_in("draw [1].first(1), |>")).to eq(["draw(text, url, target: nil)", "url"])
  end

  it "is nobody's in a block, a lambda, or after the call" do
    expect(signature_in("draw 'a', -> { 1|> }")).to be_nil
    expect(signature_in("draw 'a' do\n1|>\nend")).to be_nil
    expect(signature_in("draw 'a' if 1|>")).to be_nil
  end

  it "names the parameters of a core method, and what the receiver holds" do
    expect(signature_in("[1].push(|>)").first).to match(/\Apush\(\*Integer \w+\) -> self\z/)
    expect(signature_in("'a'.center(|>)").first).to start_with("center(int")
    expect(signature_in("[1].map(|>)").first).to match(/\Amap\(\) \{ \|Integer( item)?\| [A-Z] \} -> Array\[[A-Z]\]\z/)
  end

  it "is found from a module's method for what every object has" do
    expect(signature_in("puts(|>)", source: "module Helper\n  def show\n    LINE\n  end\nend\n").first).to start_with("puts(")
  end
end
