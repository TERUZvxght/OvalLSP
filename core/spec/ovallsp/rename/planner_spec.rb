# frozen_string_literal: true

RSpec.describe Ovallsp::Rename::Planner do
  let(:workspace_index) { Ovallsp::WorkspaceIndex.new }
  # One stack, assembled where the server assembles its own (042's D8).
  let(:stack) { build_analysis_stack(workspace_index: workspace_index, model_registry: model_registry) }
  let(:hierarchy_index) { stack.hierarchy_index }
  let(:method_resolver) { stack.method_resolver }
  let(:local_inferencer) { stack.local_inferencer }
  let(:model_registry) { Ovallsp::Models::ModelRegistry.new }
  let(:reference_index) { Ovallsp::Semantic::ReferenceIndex.new }
  let(:reference_resolver) do
    Ovallsp::Semantic::ReferenceResolver.new(
      workspace_index: workspace_index, method_resolver: method_resolver, local_inferencer: local_inferencer,
      model_registry: model_registry
    )
  end

  subject(:planner) do
    described_class.new(workspace_index: workspace_index, reference_index: reference_index,
                        hierarchy_index: hierarchy_index)
  end

  def index_source(text, uri: "file:///a.rb")
    document = Ovallsp::TextDocument.new(uri: uri, text: text, version: 1, language_id: "ruby")
    summary = Ovallsp::ParserService.new.summarize(document)
    workspace_index.replace_file(summary)
    hierarchy_index.replace_file(summary)
    references = reference_resolver.resolve(document, summary.reference_candidates, uri: uri, generation: 1)
    reference_index.replace_file(uri: uri, references: references)
    document
  end

  def sym(kind:, owner:, name:) = Ovallsp::Index::SymbolId.new(kind: kind, owner: owner, name: name, discriminator: nil)

  it "returns an empty (no-op) plan when target is nil" do
    plan = planner.plan(nil, new_name: "whatever", generation: 1)

    expect(plan.target).to be_nil
    expect(plan.confirmed_edits).to eq([])
  end

  describe "local variable rename" do
    it "renames only the references sharing this local's exact scope" do
      index_source("def a\n  x = 1\n  x\nend\n\ndef b\n  x = 2\n  x\nend\n")
      # Resolve the real target's SymbolId rather than guessing its scope id.
      document = Ovallsp::TextDocument.new(uri: "file:///a.rb", text: "def a\n  x = 1\n  x\nend\n\ndef b\n  x = 2\n  x\nend\n", version: 1, language_id: "ruby")
      summary = Ovallsp::ParserService.new.summarize(document)
      candidate = summary.reference_candidates.find { |c| c.kind == :local_variable && c.location[:start][:line] == 1 }
      resolved = reference_resolver.resolve(document, [candidate], uri: "file:///a.rb", generation: 1).first

      plan = planner.plan(resolved.symbol_id, new_name: "y", generation: 1)

      lines = plan.confirmed_edits.map { |e| e[:range][:start][:line] }
      expect(lines).to contain_exactly(1, 2) # scope `a`'s `x` only, never scope `b`'s
      expect(plan.confirmed_edits).to all(include(new_text: "y"))
    end

    it "refuses an invalid local variable name" do
      index_source("x = 1\nx\n")
      document = Ovallsp::TextDocument.new(uri: "file:///a.rb", text: "x = 1\nx\n", version: 1, language_id: "ruby")
      summary = Ovallsp::ParserService.new.summarize(document)
      candidate = summary.reference_candidates.find { |c| c.kind == :local_variable }
      resolved = reference_resolver.resolve(document, [candidate], uri: "file:///a.rb", generation: 1).first

      plan = planner.plan(resolved.symbol_id, new_name: "NotValid!", generation: 1)

      expect(plan.confirmed_edits).to eq([])
      expect(plan.refused?).to be(true)
    end
  end

  # **A Ruby keyword was accepted as a method's new name**, because
  # `#valid_identifier?` applied `reserved_word?` only when the kind was
  # `:local_variable`. The method patterns match every keyword, so
  # `end`, `if`, `class` and `def` all passed.
  #
  # Where it breaks is the call site, not the definition. Taken from the
  # interpreter rather than reasoned about:
  #
  #   $ ruby -e 'begin; eval(%q{class Z; def end; 1; end; def go; self.end; end; end}); puts "legal"; rescue SyntaxError; puts "SyntaxError"; end'
  #   # => legal
  #   # ruby 3.4.10
  #
  #   $ ruby -e 'begin; eval(%q{class Z; def if; 1; end; def go; if; end; end}); puts "legal"; rescue SyntaxError; puts "SyntaxError"; end'
  #   # => SyntaxError
  #   # ruby 3.4.10
  #
  # So `def end` is legal Ruby and a *receiverless* call to it is not --
  # which is the shape a rename produces, since it rewrites the
  # definition and every reference including the bare ones.
  #
  # Constants are already safe and not by accident: their pattern
  # requires a leading capital, and every Ruby keyword is lower case.
  describe "a Ruby keyword as the new name" do
    it "refuses it for an instance method" do
      index_source("class Widget\n  def value\n    1\n  end\n\n  def go\n    value\n  end\nend\n")

      plan = planner.plan(sym(kind: :instance_method, owner: "::Widget", name: "value"),
                          new_name: "if", generation: 1)

      expect(plan.refused?).to be(true)
      expect(plan.confirmed_edits).to eq([])
    end

    it "refuses it for a singleton method" do
      index_source("class Widget\n  def self.value\n    1\n  end\nend\n")

      plan = planner.plan(sym(kind: :singleton_method, owner: "::Widget", name: "value"),
                          new_name: "end", generation: 1)

      expect(plan.refused?).to be(true)
    end

    # **The controls.** Without them, a planner that refused every method
    # rename would pass both examples above.
    it "still renames a method to an ordinary name" do
      index_source("class Widget\n  def value\n    1\n  end\n\n  def go\n    value\n  end\nend\n")

      plan = planner.plan(sym(kind: :instance_method, owner: "::Widget", name: "value"),
                          new_name: "amount", generation: 1)

      expect(plan.refused?).to be(false)
      expect(plan.confirmed_edits).not_to be_empty
    end

    # A name that merely *contains* a keyword is ordinary, and refusing it
    # would be the rule reaching too far.
    it "still renames a method to a name a keyword is a prefix of" do
      index_source("class Widget\n  def value\n    1\n  end\nend\n")

      plan = planner.plan(sym(kind: :instance_method, owner: "::Widget", name: "value"),
                          new_name: "ending", generation: 1)

      expect(plan.refused?).to be(false)
    end

    # **`world!` and `world?` are ordinary method names and were refused.**
    # The keyword test was `Prism.parse("#{name} = nil")` for methods as
    # well as locals, and neither is a legal assignment target -- so the
    # commonest naming convention in Ruby was rejected as though it were
    # `end`. A local variable and a method are different grammars, and the
    # question a method's rename actually asks is whether the *bare call*
    # a rename writes is legal:
    #
    #   $ ruby -rprism -e '
    #   %w[world world! world? nil self if end].each do |n|
    #     r = Prism.parse(n)
    #     node = r.success? ? r.value.statements&.body&.first : nil
    #     puts format("%-7s parse=%-5s node=%s", n, r.success?,
    #                 node ? node.class.name.split("::").last : "-")
    #   end
    #   '
    #   # => world   parse=true  node=CallNode
    #   #    world!  parse=true  node=CallNode
    #   #    world?  parse=true  node=CallNode
    #   #    nil     parse=true  node=NilNode
    #   #    self    parse=true  node=SelfNode
    #   #    if      parse=false node=-
    #   #    end     parse=false node=-
    #   # ruby 3.4.10, prism 1.9.0
    #
    # Parsing alone is not the test: `nil` and `self` parse and are not
    # calls, so a method renamed to either would break every call site.
    # The node has to *be* a receiverless call of that name. Found by the
    # 2026-09-05 critical review, R08.
    %w[world! world?].each do |name|
      it "renames a method to #{name}" do
        index_source("class Widget\n  def value\n    1\n  end\n\n  def go\n    value\n  end\nend\n")

        plan = planner.plan(sym(kind: :instance_method, owner: "::Widget", name: "value"),
                            new_name: name, generation: 1)

        expect(plan.refused?).to be(false)
        expect(plan.confirmed_edits).not_to be_empty
      end
    end

    %w[nil self true __FILE__].each do |name|
      it "still refuses #{name}, which parses and is not a call" do
        index_source("class Widget\n  def value\n    1\n  end\nend\n")

        plan = planner.plan(sym(kind: :instance_method, owner: "::Widget", name: "value"),
                            new_name: name, generation: 1)

        expect(plan.refused?).to be(true)
      end
    end

    # A local is still asked the assignment question, which is its own
    # grammar: `world!` is not a legal local name.
    it "still refuses a bang name for a local variable" do
      source = "def go\n  count = 1\n  count\nend\n"
      index_source(source)
      document = Ovallsp::TextDocument.new(uri: "file:///a.rb", text: source, version: 1, language_id: "ruby")
      summary = Ovallsp::ParserService.new.summarize(document)
      candidate = summary.reference_candidates.find { |c| c.kind == :local_variable }
      resolved = reference_resolver.resolve(document, [candidate], uri: "file:///a.rb", generation: 1).first

      expect(planner.plan(resolved.symbol_id, new_name: "world!", generation: 1).refused?).to be(true)
    end
  end

  # **Four ways a rename changed what the program answers**, none of
  # which breaks its syntax, so no parse check sees them. Each pair below
  # is what Ruby prints before and after the rename this planner offered:
  #
  #   $ ruby -e 'def go; total=0; [1,2].each { |x| total += x }; total; end; p go'
  #   # => 3
  #   # ruby 3.4.10
  #
  #   $ ruby -e 'def go; x=0; [1,2].each { |x| x += x }; x; end; p go'
  #   # => 0
  #   # ruby 3.4.10
  #
  #   $ ruby -e 'class W; def helper; 99; end; def go; total=0; total+helper; end; end; p W.new.go'
  #   # => 99
  #   # ruby 3.4.10
  #
  #   $ ruby -e 'class W; def helper; 99; end; def go; helper=0; helper+helper; end; end; p W.new.go'
  #   # => 0
  #   # ruby 3.4.10
  #
  #   $ ruby -e 'class B; def shared; "base"; end; end; class C < B; def own; "own"; end; end; p [C.new.shared, C.new.own]'
  #   # => ["base", "own"]
  #   # ruby 3.4.10
  #
  #   $ ruby -e 'class B; def shared; "base"; end; end; class C < B; def shared; "own"; end; end; p C.new.shared'
  #   # => "own"
  #   # ruby 3.4.10
  #
  #   $ ruby -e 'class W; def go; @a=1; @b=2; @a+@b; end; end; p W.new.go'
  #   # => 3
  #   # ruby 3.4.10
  #
  #   $ ruby -e 'class W; def go; @b=1; @b=2; @b+@b; end; end; p W.new.go'
  #   # => 4
  #   # ruby 3.4.10
  #
  # The shape they share is that the conflict check asks what the new
  # name means in *one* place -- the target's own scope frame, or the
  # method's own owner -- and the name can already mean something in a
  # neighbouring one.
  describe "a new name that already means something" do
    def local_target(source, name)
      document = index_source(source)
      summary = Ovallsp::ParserService.new.summarize(document)
      candidate = summary.reference_candidates.find { |c| c.name.to_s == name }
      reference_resolver.resolve(document, [candidate], uri: "file:///a.rb", generation: 1).first.symbol_id
    end

    it "refuses a local renamed onto a name a nested block binds" do
      target = local_target("def go\n  total = 0\n  [1].each { |x| total += x }\n  total\nend\n", "total")

      plan = planner.plan(target, new_name: "x", generation: 1)

      expect(plan.refused?).to be(true)
    end

    it "refuses a local renamed onto a method called receiverlessly in the same scope" do
      target = local_target("class W\n  def helper; 1; end\n  def go\n    total = 0\n    total + helper\n  end\nend\n", "total")

      plan = planner.plan(target, new_name: "helper", generation: 1)

      expect(plan.refused?).to be(true)
    end

    it "refuses a method renamed onto a name its superclass declares" do
      index_source("class Base\n  def shared; 1; end\nend\nclass Child < Base\n  def own; 2; end\nend\n")

      plan = planner.plan(sym(kind: :instance_method, owner: "::Child", name: "own"),
                          new_name: "shared", generation: 1)

      expect(plan.refused?).to be(true)
    end

    it "refuses an ivar renamed onto one already in use" do
      target = local_target("class W\n  def go\n    @a = 1\n    @b = 2\n    @a + @b\n  end\nend\n", "@a")

      plan = planner.plan(target, new_name: "@b", generation: 1)

      expect(plan.refused?).to be(true)
    end

    # **The controls**, and they carry the whole risk of this change:
    # rename that refuses too readily is its own defect, and `024.28` is
    # already a live complaint about one refusal. Each of these is a
    # rename a user legitimately wants.
    # **The measurement that sent the first attempt back.** The refusal
    # was written file-wide, on the reasoning that a scope id carries no
    # nesting so the file is the only computable unit. Driven over 120
    # activesupport files, renaming each `def`'s first local onto a local
    # a *different* `def` binds -- which Ruby accepts every time -- it
    # refused **32 of 32**. Rename refuses mutely, so that is the feature
    # silently doing nothing.
    #
    # The enclosing `def`'s own range is computable from what the index
    # already holds, and it is the unit that matters: a binding outside
    # it cannot capture anything inside it. Re-driven after the change,
    # over pairs in genuinely different `def`s: **19 of 20 applied**, and
    # the one refusal is a true one -- `name_error.rb`'s `missing_name`
    # calls `name` receiverlessly, so a local named `name` really would
    # shadow it.
    it "still renames a local onto a name only a different method binds" do
      target = local_target("class W\n  def one\n    total = 0\n    total\n  end\n\n  def two\n    other = 1\n    other\n  end\nend\n", "total")

      plan = planner.plan(target, new_name: "other", generation: 1)

      expect(plan.refused?).to be(false)
      expect(plan.confirmed_edits).not_to be_empty
    end

    it "still renames a local onto a method called with arguments, which Ruby never captures" do
      target = local_target("class W\n  def helper(n); n; end\n  def go\n    total = 0\n    total + helper(1)\n  end\nend\n", "total")

      plan = planner.plan(target, new_name: "helper", generation: 1)

      expect(plan.refused?).to be(false)
    end

    it "still renames a local to a name nothing else uses" do
      target = local_target("def go\n  total = 0\n  [1].each { |x| total += x }\n  total\nend\n", "total")

      plan = planner.plan(target, new_name: "running_sum", generation: 1)

      expect(plan.refused?).to be(false)
      expect(plan.confirmed_edits).not_to be_empty
    end

    it "still renames a method to a name no ancestor declares" do
      index_source("class Base\n  def shared; 1; end\nend\nclass Child < Base\n  def own; 2; end\nend\n")

      plan = planner.plan(sym(kind: :instance_method, owner: "::Child", name: "own"),
                          new_name: "mine", generation: 1)

      expect(plan.refused?).to be(false)
    end

    it "still renames an ivar to one nothing else uses" do
      target = local_target("class W\n  def go\n    @a = 1\n    @b = 2\n    @a + @b\n  end\nend\n", "@a")

      plan = planner.plan(target, new_name: "@count", generation: 1)

      expect(plan.refused?).to be(false)
    end
  end

  describe "constant rename" do
    it "renames the class declaration and every resolved reference" do
      index_source("class Widget\nend\n\nWidget.new\n")

      plan = planner.plan(sym(kind: :class, owner: nil, name: "::Widget"), new_name: "Gadget", generation: 1)

      expect(plan.confirmed_edits.size).to eq(2) # the declaration + the "Widget.new" reference
      expect(plan.confirmed_edits).to all(include(new_text: "Gadget"))
    end

    it "refuses when the new constant name collides with an existing type" do
      index_source("class Widget\nend\n\nclass Gadget\nend\n")

      plan = planner.plan(sym(kind: :class, owner: nil, name: "::Widget"), new_name: "Gadget", generation: 1)

      expect(plan.confirmed_edits).to eq([])
      expect(plan.conflicts).not_to be_empty
    end

    it "renames only the class's own identifier in a compact-nested declaration, leaving it inside its namespace" do
      # Found by the Task 014-018 independent review: `class Foo::Bar`'s
      # name_location previously spanned the whole "Foo::Bar" text, so
      # applying this edit replaced it wholesale -- `class Foo::Bar`
      # became `class Container`, silently dropping the class out of the
      # `Foo` namespace instead of renaming just the `Bar` identifier.
      text = "module Foo\nend\n\nclass Foo::Bar\nend\n"
      index_source(text)

      plan = planner.plan(sym(kind: :class, owner: nil, name: "::Foo::Bar"), new_name: "Container", generation: 1)

      decl_edit = plan.confirmed_edits.find { |e| e[:range][:start][:line] == 3 }
      expect(decl_edit).not_to be_nil
      before = decl_edit[:range][:start][:character]
      after = decl_edit[:range][:end][:character]
      expect(text.lines[3][0...before]).to eq("class Foo::")
      expect(text.lines[3][before...after]).to eq("Bar")
    end

    # **prepareRename has only declarations to go on.** `024.244`. The
    # workspace-wide reference index is rebuilt lazily, and pressing F2
    # is the first thing an editor does -- so the id a caret on a class
    # resolves to has to be the id its declaration is stored under. For a
    # class written inside a `module` body it was not, and the class was
    # refused outright while the identical caret on the compact spelling
    # was offered.
    #
    # The reference index is left empty on purpose: populating it hides
    # the defect, because the *use* sites resolved to the same wrong id
    # and prepare then answered from those instead of from the
    # declaration. The compact spelling in the same fixture is the
    # control -- it was already offered and has to stay offered.
    it "offers a class written inside a module body with the reference index still cold" do
      text = "module Api\n  class Widget\n  end\nend\n\nclass Api2::Widget2\nend\n"
      document = Ovallsp::TextDocument.new(uri: "file:///a.rb", text: text, version: 1, language_id: "ruby")
      summary = Ovallsp::ParserService.new.summarize(document)
      workspace_index.replace_file(summary)
      hierarchy_index.replace_file(summary)

      at = lambda do |line|
        candidate = summary.reference_candidates.find { |c| c.kind == :constant && c.location[:start][:line] == line }
        reference_resolver.resolve(document, [candidate], uri: "file:///a.rb", generation: 1).first.symbol_id
      end

      expect(planner.prepare(at.call(1))).to eq(placeholder: "Widget")
      expect(planner.prepare(at.call(5))).to eq(placeholder: "Widget2")
    end

    # The target's `owner` is the module, because that is what a class
    # written inside a `module` body is declared under. It read `nil`
    # here while a use of the name resolved to `nil` as well, so the two
    # agreed about an identity the index does not hold and this example
    # passed without either side naming the declaration.
    it "renames only the identifier segment of a compact-nested constant reference, keeping its namespace prefix intact" do
      text = "module Foo\n  class Bar\n  end\nend\n\nFoo::Bar.new\n"
      index_source(text)

      plan = planner.plan(sym(kind: :class, owner: "::Foo", name: "::Foo::Bar"), new_name: "Container", generation: 1)

      ref_edit = plan.confirmed_edits.find { |e| e[:range][:start][:line] == 5 }
      expect(ref_edit).not_to be_nil
      before = ref_edit[:range][:start][:character]
      after = ref_edit[:range][:end][:character]
      expect(text.lines[5][0...before]).to eq("Foo::")
      expect(text.lines[5][before...after]).to eq("Bar")
    end
  end

  describe "method rename" do
    it "renames an implicit-self call along with its declaration" do
      index_source("class Widget\n  def a\n  end\n\n  def b\n    a\n  end\nend\n")

      plan = planner.plan(sym(kind: :instance_method, owner: "::Widget", name: "a"), new_name: "renamed", generation: 1)

      expect(plan.confirmed_edits.size).to eq(2) # `def a` + the `a` call inside `b`
      expect(plan.confirmed_edits).to all(include(new_text: "renamed"))
    end

    it "renames only this exact declaration, never a same-named method on an unrelated class (override chain safety)" do
      index_source(<<~RUBY)
        class Company
          def name
          end
        end

        class Widget
          def name
          end
        end
      RUBY

      plan = planner.plan(sym(kind: :instance_method, owner: "::Company", name: "name"), new_name: "title", generation: 1)

      expect(plan.confirmed_edits.size).to eq(1) # only Company#name's own declaration, not Widget#name
    end

    it "refuses when the new method name is already declared on the same owner" do
      index_source("class Widget\n  def a\n  end\n\n  def b\n  end\nend\n")

      plan = planner.plan(sym(kind: :instance_method, owner: "::Widget", name: "a"), new_name: "b", generation: 1)

      expect(plan.confirmed_edits).to eq([])
      expect(plan.conflicts).not_to be_empty
    end
  end

  describe "generated Rails method refusal" do
    it "refuses to rename a route helper" do
      target = sym(kind: :route_helper, owner: nil, name: "user")

      plan = planner.plan(target, new_name: "person", generation: 1)

      expect(plan.confirmed_edits).to eq([])
      expect(plan.warnings.first).to include("route")
    end

    it "refuses to rename an Active Record association" do
      target = sym(kind: :active_record_association, owner: "Company", name: "orders")

      plan = planner.plan(target, new_name: "purchases", generation: 1)

      expect(plan.confirmed_edits).to eq([])
      expect(plan.warnings.first).to include("association")
    end
  end

  describe "#prepare" do
    it "returns a placeholder for a renameable symbol" do
      index_source("class Widget\nend\n")

      result = planner.prepare(sym(kind: :class, owner: nil, name: "::Widget"))

      expect(result).to eq({ placeholder: "Widget" })
    end

    it "returns nil for a generated Rails method" do
      result = planner.prepare(sym(kind: :route_helper, owner: nil, name: "user"))

      expect(result).to be_nil
    end

    it "returns nil for a symbol with no known locations" do
      result = planner.prepare(sym(kind: :class, owner: nil, name: "::NeverIndexed"))

      expect(result).to be_nil
    end

    it "returns nil for a nil target" do
      expect(planner.prepare(nil)).to be_nil
    end
  end

  # `attr_accessor :name` spells `name`, `name=` and `@name` in one word, so
  # they are renamed together or the class stops working. What other macros
  # read from their argument is more than names -- `delegate` calls the
  # method on its target, `enum` stores it -- and those are refused.
  describe "a method declared by a DSL rather than a `def`" do
    def renamed(source, name, to: "title", kind: :instance_method)
      index_source(source)
      plan = planner.plan(sym(kind: kind, owner: "::Widget", name: name), new_name: to, generation: 1)
      expect(plan.warnings).to eq([])
      apply(source, plan.confirmed_edits)
    end

    def apply(source, edits)
      lines = source.lines
      edits.sort_by { |edit| edit[:range][:start].values_at(:line, :character) }.reverse_each do |edit|
        from, to = edit[:range].values_at(:start, :end)
        lines[from[:line]][from[:character]...to[:character]] = edit[:new_text]
      end
      lines.join
    end

    before { index_source("class Widget\n  def describe = 1\nend\n") }

    it "renames what `attr_accessor` makes of its one word together" do
      source = <<~RUBY
        class Widget
          attr_accessor :name
          def initialize = @name = "a"
          def describe = name
          def rename(to) = self.name = to
        end
        Widget.new.name += "b"
      RUBY
      expected = source.gsub("name +=", "title +=").gsub("@name", "@title").gsub(":name", ":title")
                       .gsub("= name", "= title").gsub("self.name", "self.title")

      ["name", "name="].each { |member| expect(renamed(source, member)).to eq(expected) }
    end

    it "renames the instance variable an `attr_reader` reads with the method" do
      source = "class Widget\n  attr_reader :name\n  def initialize = @name = 1\nend\nclass Small < Widget\n  def go = @name\nend\n"

      expect(renamed(source, "@name", to: "@title", kind: :ivar)).to eq(source.gsub("name", "title"))
    end

    it "renames a scope" do
      source = "class Widget\n  scope :recent, -> { all }\nend\nWidget.recent\n"

      expect(renamed(source, "recent", to: "latest", kind: :singleton_method)).to eq(source.gsub("recent", "latest"))
    end

    it "refuses what a macro reads as more than a name, and says which" do
      index_source("class Widget\n  delegate :name, to: :owner\n  def go = name\nend\n")
      target = sym(kind: :instance_method, owner: "::Widget", name: "name")
      plan = planner.plan(target, new_name: "title", generation: 1)

      expect(planner.prepare(target)).to be_nil
      expect(plan.confirmed_edits).to eq([])
      expect(plan.warnings.join).to include("`delegate`")
    end

    it "refuses a name Ruby calls" do
      index_source("class Widget\n  def initialize = 1\n  def to_s = \"w\"\n  def label = to_s\nend\n")

      %w[initialize to_s].each do |name|
        expect(planner.symbol_refusal(sym(kind: :instance_method, owner: "::Widget", name: name))).to include("Ruby calls")
      end
      expect(planner.symbol_refusal(sym(kind: :instance_method, owner: "::Widget", name: "label"))).to be_nil
    end

    # A plugin's declaration also carries no `name_location` -- it records
    # the synthetic `PLUGIN_LOCATION` -- so keying the refusal on that
    # would disable rename for a method the workspace writes with a real
    # `def` merely because a plugin also registered the name. The refusal
    # is about a *macro* declaration, which is what `origin: :generated`
    # says.
    it "still renames a `def` a plugin also registered" do
      workspace_index.replace_file(
        Ovallsp::Index::FileSummary.new(
          uri: "file:///plugin.rb", content_hash: "p", document_version: 1,
          declarations: [
            Ovallsp::Index::Declaration.new(
              symbol_id: sym(kind: :instance_method, owner: "::Widget", name: "describe"),
              location: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } },
              visibility: :public, parameters: [], origin: :plugin
            )
          ],
          diagnostics: [], ancestor_facts: [], alias_facts: [], reference_candidates: [],
          generated_method_facts: []
        )
      )

      expect(planner.prepare(sym(kind: :instance_method, owner: "::Widget", name: "describe"))).not_to be_nil
    end

    it "still renames a method the same class declares with `def`" do
      plan = planner.plan(sym(kind: :instance_method, owner: "::Widget", name: "describe"),
                          new_name: "explain", generation: 1)

      expect(plan.confirmed_edits).not_to be_empty
      expect(plan.warnings).to eq([])
    end
  end

  # The name is what binds an override to what it overrides:
  #
  #   $ ruby -e '
  #   class Parent2; def world = 1; end
  #   class Child2 < Parent2; def hello = super + 1; end
  #   begin; Child2.new.hello; rescue NoMethodError => e; puts e.message; end
  #   '
  #   # => super: no superclass method 'hello' for an instance of Child2
  #   # ruby 3.4.10
  #
  # so every end of it is renamed, whichever was asked for.
  describe "a method that overrides or is overridden" do
    def lines_renamed(source, owner, name)
      index_source(source)
      plan = planner.plan(sym(kind: :instance_method, owner: owner, name: name), new_name: "renamed", generation: 1)
      plan.confirmed_edits.map { |edit| edit[:range][:start][:line] }.sort
    end

    it "renames both ends, from either" do
      pair = "class Parent\n  def hello = 1\nend\nclass Child < Parent\n  def hello = super + 1\nend\n"

      %w[::Parent ::Child].each { |owner| expect(lines_renamed(pair, owner, "hello")).to eq([1, 4]) }
    end

    it "renames every class that overrides the same method" do
      source = "class Parent\n  def hello = 1\nend\nclass A < Parent\n  def hello = 2\nend\nclass B < Parent\n  def hello = 3\nend\nB.new.hello\n"

      expect(lines_renamed(source, "::A", "hello")).to eq([1, 4, 7, 9])
    end

    it "renames through an included module" do
      source = "module Greets\n  def hello = 1\nend\nclass Child\n  include Greets\n  def hello = super\nend\n"

      expect(lines_renamed(source, "::Greets", "hello")).to eq([1, 5])
    end

    # `#method_owners` answers `::Object` and `#ancestors` `Object`.
    it "renames through a workspace Object" do
      source = "class Object\n  def blankish? = 1\nend\nclass A8\n  def blankish? = 2\nend\n"

      expect(lines_renamed(source, "::A8", "blankish?")).to eq([1, 4])
    end

    it "leaves a name an unrelated class also declares" do
      expect(lines_renamed("class A\n  def shared = 1\nend\nclass B\n  def shared = 2\nend\n", "::A", "shared")).to eq([1])
    end

    it "refuses a new name a subclass has" do
      index_source("class Parent\n  def hello = 1\nend\nclass Child < Parent\n  def world = 2\nend\n")
      plan = planner.plan(sym(kind: :instance_method, owner: "::Parent", name: "hello"), new_name: "world", generation: 1)

      expect(plan.refused?).to be(true)
      expect(plan.warnings.join).to include("`world` is already declared by `Child`")
    end
  end

  it "lists the calls it cannot be certain of" do
    index_source("class Order\n  def total = 1\nend\nOrder.new.total\ndef go(thing) = thing.total\n[1].total\n")
    plan = planner.plan(sym(kind: :instance_method, owner: "::Order", name: "total"), new_name: "sum", generation: 1)

    expect(plan.confirmed_edits.map { |edit| edit[:range][:start][:line] }).to contain_exactly(1, 3)
    expect(plan.dynamic_candidates.map { |place| place[:range][:start][:line] }).to include(4)
  end
end
