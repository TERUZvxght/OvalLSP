# frozen_string_literal: true

require "tmpdir"

# The signatures a gem ships with itself.
RSpec.describe Ovallsp::Library::Session, "gem signatures" do
  let(:signatures) { Ovallsp::Signatures::Environment.new }
  let(:session) do
    described_class.new(analysis: build_analysis_stack, mutex: Mutex.new, logger: Ovallsp::Logger.new(io: StringIO.new),
                        cache_root: File.join(@root, "cache"))
  end

  around { |example| Dir.mktmpdir { |root| @root = File.realpath(root) and example.run } }

  def write(path, text)
    file = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, text)
  end

  def gems(*names)
    session.instance_variable_set(:@gems, names.map do |name|
      Ovallsp::Library::InstalledGem.new(name: name, version: "1.0", path: File.join(@root, "gems/#{name}-1.0"))
    end)
  end

  def returned(name)
    symbol = Ovallsp::Index::SymbolId.new(kind: :singleton_method, owner: "::#{name}", name: "go", discriminator: nil)
    signatures.method_signatures(symbol)&.overloads&.first&.return_type&.to_s
  end

  it "answers what a gem's own signatures say" do
    write("gems/native-1.0/sig/native.rbs", "module Native\n  def self.go: () -> Integer\nend\n")
    gems("native")
    signatures.load(workspace_root: nil, bundle_context: session.signature_paths([]))

    expect(returned("Native")).to eq("Integer")
  end

  it "leaves a gem out that RBS describes itself, or that has none" do
    write("gems/logger-1.0/sig/logger.rbs", "class Logger\nend\n")
    write("gems/plain-1.0/lib/plain.rb", "")
    gems("logger", "plain")

    expect(session.signature_paths(signatures.stdlib_library_names)).to eq([])
  end

  # The layout and the lockfile are what `rbs collection install` writes.
  describe "a project's collection" do
    def collected(*gems)
      write("rbs_collection.lock.yaml", <<~YAML)
        path: ".gem_rbs_collection"
        gems:
        #{gems.map { |name| "- name: #{name}\n  version: '1.2'\n  source:\n    type: git\n" }.join}
      YAML
      gems.each { |name| write(".gem_rbs_collection/#{name}/1.2/#{name}.rbs", "module #{name.capitalize}\n  def self.go: () -> Symbol\nend\n") }
    end

    before { session.instance_variable_set(:@root, @root) }

    it "describes a gem that has no signatures of its own, and wins over one that has" do
      write("gems/native-1.0/sig/native.rbs", "module Native\n  def self.go: () -> Integer\nend\n")
      gems("native", "plain")
      collected("native", "plain")
      signatures.load(workspace_root: nil, bundle_context: session.signature_paths([]))

      expect([returned("Native"), returned("Plain")]).to eq(%w[Symbol Symbol])
    end

    it "is nothing where it is not installed, or its lockfile cannot be read" do
      write("rbs_collection.lock.yaml", "path: '.gem_rbs_collection'\ngems:\n- name: gone\n  version: '1'\n")
      expect(session.signature_paths([])).to eq([])

      write("rbs_collection.lock.yaml", "- [")
      expect(session.signature_paths([])).to eq([])
    end
  end

  it "loses nothing else to one that cannot be read" do
    write("gems/broken-1.0/sig/broken.rbs", "module Broken\n  def go: (\n")
    write("gems/native-1.0/sig/native.rbs", "module Native\n  def self.go: () -> Integer\nend\n")
    write("project/sig/own.rbs", "module Own\n  def self.go: () -> String\nend\n")
    gems("broken", "native")
    signatures.load(workspace_root: File.join(@root, "project"), bundle_context: session.signature_paths([]))

    expect([returned("Native"), returned("Own")]).to eq(%w[Integer String])
    expect(signatures.diagnostics.map { |found| found[:message] }).to include(a_string_including("broken-1.0"))
  end

  it "keeps the project's signatures where a gem's contradict them" do
    write("gems/twice-1.0/sig/twice.rbs", "class Own\nend\n")
    write("project/sig/own.rbs", "module Own\n  def self.go: () -> String\nend\n")
    gems("twice")
    signatures.load(workspace_root: File.join(@root, "project"), bundle_context: session.signature_paths([]))

    expect(returned("Own")).to eq("String")
  end
end
