# frozen_string_literal: true

require "prism"
require "ovallsp"
require_relative "../../support/cursor_requests"

# The edits offered for a report, applied to the file they are for.
RSpec.describe "fixing what is reported", :cursor do
  before { server.instance_variable_get(:@method_resolver).library_state = :complete }

  def fixes(source)
    open_file(server, "file:///fix.rb", source)
    document = server.instance_variable_get(:@document_store).fetch(uri: "file:///fix.rb")
    engine = server.instance_variable_get(:@diagnostics_engine)
    findings = engine.analyze(document: document, semantic_context: server.send(:diagnostics_semantic_context), mode: :safe)
    actions = findings.flat_map do |finding|
      server.send(:code_action_result, textDocument: { uri: "file:///fix.rb" }, range: finding.range,
                                       context: { diagnostics: [{ source: "ovallsp", code: finding.code,
                                                                  message: finding.message, range: finding.range }] })
    end
    actions.to_h { |action| [action[:title], applied(source, action[:edit][:changes]["file:///fix.rb"].first)] }
  end

  def applied(source, edit)
    document = Ovallsp::TextDocument.new(uri: "file:///x", text: source, version: 1, language_id: "ruby")
    first, last = edit[:range].values_at(:start, :end).map { |place| document.position_to_char_offset(place) }
    source[0...first] + edit[:newText] + source[last..]
  end

  it "defines a class method for a call on the class" do
    expect(fixes("class Tool\n  def go = 1\nend\nTool.absent(1)\n")["Define `self.absent` in Tool"])
      .to eq("class Tool\n  def go = 1\n  def self.absent(arg1)\n  end\nend\nTool.absent(1)\n")
  end

  it "defines a method for a call with no receiver" do
    expect(fixes("class Tool\n  def go\n    absent(1)\n  end\nend\n")["Define `absent` in Tool"])
      .to include("  def absent(arg1)\n  end\nend\n")
  end

  it "defines a method called from outside above what is private" do
    fixed = fixes("class Tool\n  def go = 1\n\n  private\n\n  def kept = 2\nend\nTool.new.absent\n")["Define `absent` in Tool"]

    expect(fixed).to include("  def absent\n  end\n\n  private\n")
  end

  it "offers the method that was most likely meant" do
    expect(fixes("class Tool\n  def sharpen = 1\nend\nTool.new.sharpn\n")["Change to `sharpen`"]).to end_with("Tool.new.sharpen\n")
  end

  it "offers the constant that was most likely meant" do
    expect(fixes("class Hammer\nend\nHamer.new\n")["Change to `Hammer`"]).to end_with("Hammer.new\n")
  end

  it "offers no name that is not close" do
    expect(fixes("class Tool\n  def sharpen = 1\nend\nTool.new.absent\n").keys).to eq(["Define `absent` in Tool"])
  end

  describe "a route helper" do
    before do
      routes = [{ name: "user", requiredParts: ["id"] }, { name: "users", requiredParts: [] }]
      server.instance_variable_get(:@route_registry).replace(routes)
    end

    def offered(call) = fixes("class Page\n  def go = #{call}\nend\n").keys.grep(/\AChange/)

    it "keeps to a path where a path was written, and to a URL where a URL was" do
      expect(offered("usr_path(1)")).to eq(["Change to `user_path`"])
      expect(offered("usr_url(1)")).to eq(["Change to `user_url`"])
    end

    it "offers no helper that needs an argument the call does not give" do
      expect(offered("usr_path")).to eq(["Change to `users_path`"])
    end
  end
end
