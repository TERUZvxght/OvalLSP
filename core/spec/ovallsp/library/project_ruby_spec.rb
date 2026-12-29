# frozen_string_literal: true

require "tmpdir"

# A project on another Ruby than the one running the server.
RSpec.describe Ovallsp::Library::Session, "the project's own gem directory", :installed_gems do
  def write(path, text)
    FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
    File.write(File.join(@root, path), text)
  end

  around { |example| Dir.mktmpdir { |root| @root = File.realpath(root) and example.run } }

  before do
    write("project/Gemfile.lock", "GEM\n  remote: https://rubygems.org/\n  specs:\n    handsaw (1.0)\n\nDEPENDENCIES\n  handsaw\n")
    write("their-ruby/gems/handsaw-1.0/lib/handsaw.rb", "class Handsaw\n  def cut = 1\nend\n")
  end

  # The server's own thread for this is not waited on: what it was told is
  # what is asked about.
  def gems_seen(options)
    server = Ovallsp::Server.new(input: StringIO.new, output: StringIO.new, logger: Ovallsp::Logger.new(io: StringIO.new),
                                 workspace_root: File.join(@root, "project"))
    server.send(:dispatch, jsonrpc: "2.0", id: 1, method: "initialize",
                           params: { capabilities: {}, initializationOptions: options })
    session = server.instance_variable_get(:@library)
    session.load(File.join(@root, "project"))
    session.gem_paths
  end

  it "reads the gems where the client says that Ruby keeps them" do
    home = File.join(@root, "their-ruby")

    expect(gems_seen({ gemPaths: [home] })).to eq([File.join(home, "gems/handsaw-1.0")])
  end

  it "reads this Ruby's when it is told nothing it can use" do
    expect(gems_seen({ gemPaths: ["relative", 3] })).to eq([])
    expect(gems_seen({})).to eq([])
  end
end

# A gem that is itself the project, half of it written in C.
RSpec.describe Ovallsp::Library::Session, "a project that is partly compiled", :installed_gems do
  around { |example| Dir.mktmpdir { |root| @root = File.realpath(root) and example.run } }

  def reports(source)
    File.write(File.join(@root, "Gemfile.lock"), "GEM\n  remote: https://rubygems.org/\n  specs:\n\nDEPENDENCIES\n")
    analysis = build_analysis_stack
    described_class.new(analysis: analysis, mutex: Monitor.new, logger: Ovallsp::Logger.new(io: StringIO.new),
                        cache_root: File.join(@root, "cache")).load(@root)
    document = Ovallsp::TextDocument.new(uri: "file:///a.rb", text: source, version: 1, language_id: "ruby")
    analysis.replace_file(Ovallsp::ParserService.new.summarize(document))
    Ovallsp::Diagnostics::Engine.new.analyze(
      document: document, severities: {},
      semantic_context: analysis.semantic_context(route_registry: Ovallsp::Routes::RouteRegistry.new)
    ).map(&:message)
  end

  source = "class Lexicon\n  def go = native_parse(Lexicon::Node)\nend\n"

  it "says nothing about what its classes lack" do
    FileUtils.mkdir_p(File.join(@root, "ext/parser"))
    File.write(File.join(@root, "ext/parser/extconf.rb"), "")

    expect(reports(source)).to eq([])
  end

  it "says it where all of the project is Ruby" do
    expect(reports(source)).to contain_exactly(include("native_parse"), include("Lexicon::Node"))
  end
end
