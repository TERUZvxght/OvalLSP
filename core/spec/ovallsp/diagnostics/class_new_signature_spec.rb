# frozen_string_literal: true

# `Class.new(Parent)`, under signatures that say what `new` takes in
# `Class.new` itself (rbs 4.4) as well as under those that say it in
# `Class#initialize` (rbs up to 4.0, which this repository is locked to).
#
#   $ ruby -e '
#   class Failure < StandardError; end
#   Refused = Class.new(Failure)
#   p [Refused.superclass, Class.new.superclass]
#   begin; Class.new(Failure, 1); rescue ArgumentError => e; puts e.message; end
#   '
#   # => [Failure, Object]
#   # => wrong number of arguments (given 2, expected 0..1)
#   # ruby 3.4.10
RSpec.describe "Ovallsp::Diagnostics::Engine and Class.new" do
  def messages(signatures)
    source = "class Failure < StandardError\nend\nRefused = Class.new(Failure)\nPlain = Class.new\nClass.new(Failure, 1)\n"
    document = Ovallsp::TextDocument.new(uri: "file:///a.rb", text: source, version: 1, language_id: "ruby")
    stack = Ovallsp::AnalysisStack.build(signatures: signatures)
    stack.replace_file(Ovallsp::ParserService.new.summarize(document))
    stack.method_resolver.library_state = :complete
    context = stack.semantic_context(route_registry: Ovallsp::Routes::RouteRegistry.new, generation: 1)
    Ovallsp::Diagnostics::Engine.new.analyze(document: document, semantic_context: context, mode: :safe)
                            .map { |finding| [finding.range[:start][:line], finding.message] }
  end

  let(:surplus) { [[4, "`new` takes 0..1 arguments, but 2 given"]] }

  it "takes the parent where `Class#initialize` says so" do
    expect(messages(AnalysisStackHelper.shared_signatures)).to eq(surplus)
  end

  it "takes the parent where `Class.new` says so" do
    ships_it = Gem::Version.new(RBS::VERSION) >= Gem::Version.new("4.4")
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "sig"))
      File.write(File.join(root, "sig", "class.rbs"),
                 "class Class\n  def self.new: (?Class superclass) ?{ (Class newclass) -> void } -> Class\nend\n") unless ships_it
      signatures = Ovallsp::Signatures::Environment.new.tap { |env| env.load(workspace_root: root) }
      allow(signatures).to receive(:method_signatures).and_wrap_original do |original, symbol_id|
        original.call(symbol_id) unless symbol_id.kind == :instance_method && symbol_id.owner == "::Class" && symbol_id.name == "initialize"
      end

      expect(messages(signatures)).to eq(surplus)
    end
  end
end
