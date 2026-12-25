# frozen_string_literal: true

# `024.122`. Two checks in `Engine` asked a question, could not get an
# answer, and used the *reporting* value as the fallback.
#
# `#ivar_names_tested_for_existence` answered `[]`, which reads as "this
# file is defensive about nothing" -- so a failure turned every
# `defined?(@x)` into an unassigned-ivar report. And a constant that could
# not be looked for was a constant that does not exist -- an assertion
# about the user's code, made from a question that could not be asked.
#
# Enumerating is what decides whether to assert, so a failure to
# enumerate has to decline. §0: a wrong answer is worse than no answer.
RSpec.describe "Ovallsp::Diagnostics::Engine when it cannot enumerate" do
  let(:engine) { Ovallsp::Diagnostics::Engine.new }

  describe "the ivars a file is defensive about" do
    it "answers the names when it can look" do
      root = Prism.parse("class A\n  def go\n    @x if defined?(@x)\n  end\nend\n").value

      expect(engine.send(:ivar_names_tested_for_existence, root)).to eq(["@x"])
    end

    # The distinguishing half: `[]` is the answer for a file that tests
    # nothing, and a failure must not be that same value.
    it "answers nil rather than an empty list when it cannot" do
      broken = instance_double(Prism::ProgramNode)
      allow(broken).to receive(:accept).and_raise(IOError, "gone")

      expect(engine.send(:ivar_names_tested_for_existence, broken)).to be_nil
    end
  end

  describe "whether a constant can be found" do
    def lookup(stack)
      Ovallsp::Diagnostics::ConstantLookup.new(
        Ovallsp::Diagnostics::SemanticContext.new(
          workspace_index: stack.workspace_index, hierarchy_index: stack.hierarchy_index,
          method_resolver: stack.method_resolver, local_inferencer: stack.local_inferencer,
          model_registry: Ovallsp::Models::ModelRegistry.new, route_registry: Ovallsp::Routes::RouteRegistry.new,
          signatures: stack.signatures, generation: 1
        )
      )
    end

    it "says so when it can look" do
      found = lookup(build_analysis_stack)

      expect(found.found?("String", nesting: [])).to be(true)
      expect(found.found?("DefinitelyNotAThing", nesting: [])).to be(false)
    end

    # A parent nobody can name may define anything the class refers to.
    it "declines inside a class whose ancestors cannot all be named" do
      stack = build_analysis_stack
      document = Ovallsp::TextDocument.new(uri: "file:///a.rb", version: 1, language_id: "ruby",
                                           text: "class Odd < parent_for(1)\nend\nclass Plain\nend\n")
      stack.replace_file(Ovallsp::ParserService.new.summarize(document))

      expect(lookup(stack).found?("LIMIT", nesting: ["::Odd"])).to be(true)
      expect(lookup(stack).found?("LIMIT", nesting: ["::Plain"])).to be(false)
    end
  end
end
