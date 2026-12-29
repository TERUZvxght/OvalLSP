# frozen_string_literal: true

# What a program's shape can make the server follow for ever, and what is
# left standing when something does run out of stack.
#
#   $ ruby -e '
#   class Tag
#     def parse_context = 1
#     alias_method :options, :parse_context
#   end
#   class Include < Tag
#     alias_method :parse_context, :options
#   end
#   class Base
#     def size = 1
#     alias original_size size
#   end
#   class Wide < Base
#     def size = :wide
#   end
#   p [Include.new.parse_context, Include.new.options, Wide.new.original_size, Wide.new.size]
#   '
#   # => [1, 1, 1, :wide]
#   # ruby 3.4.10
RSpec.describe "Ovallsp::Server and recursion that does not end" do
  let(:root) { File.realpath(example_tmpdir) }
  let(:output) { StringIO.new }
  let(:log) { StringIO.new }
  let(:server) do
    Ovallsp::Server.new(input: StringIO.new, output: output, logger: Ovallsp::Logger.new(io: log), workspace_root: root).tap do |server|
      server.send(:dispatch, jsonrpc: "2.0", id: 1, method: "initialize", params: { capabilities: {} })
    end
  end

  after { server.send(:shutdown_background_tasks) }

  def uri = Ovallsp::UriUtil.from_path(File.join(root, "a.rb"))

  def open_file(text)
    server.send(:dispatch, jsonrpc: "2.0", method: "textDocument/didOpen",
                           params: { textDocument: { uri: uri, text: text, version: 1, languageId: "ruby" } })
  end

  def answer(owner, name)
    id = Ovallsp::Index::SymbolId.new(kind: :instance_method, owner: owner, name: name, discriminator: nil)
    server.instance_variable_get(:@method_analyzer).summarize(symbol_id: id).return_type.to_s
  end

  def exhausted = raise(SystemStackError, "stack level too deep")

  describe "aliases that name each other" do
    it "ends where a subclass's alias names back what its parent's names" do
      open_file(<<~RUBY)
        class Tag
          attr_reader :parse_context
          alias_method :options, :parse_context
        end
        class Include < Tag
          alias_method :parse_context, :options
          def go = parse_context.foo
        end
        class Asker
          def go = Include.new.parse_context
        end
      RUBY

      expect(answer("Asker", "go")).to eq("Unknown")
      expect(log.string).not_to include("too deep")
    end

    it "ends where two names of one class are each other's alias" do
      open_file("class Odd\n  alias one two\n  alias two one\nend\nclass Asker\n  def go = Odd.new.one\nend\n")

      expect(answer("Asker", "go")).to eq("Unknown")
      expect(log.string).not_to include("too deep")
    end

    it "reaches the method both of them are" do
      open_file(<<~RUBY)
        class Tag
          def parse_context = 1
          alias_method :options, :parse_context
        end
        class Include < Tag
          alias_method :parse_context, :options
        end
        class Asker
          def mine = Include.new.parse_context
          def theirs = Include.new.options
        end
      RUBY

      expect([answer("Asker", "mine"), answer("Asker", "theirs")]).to eq(%w[Integer Integer])
    end

    it "follows an alias of an alias to an included module's method" do
      open_file(<<~RUBY)
        module Escaping
          def escape = "x"
        end
        class Page
          include Escaping
          alias safe escape
        end
        class Wiki < Page
          alias safer safe
        end
        class Asker
          def go = Wiki.new.safer
        end
      RUBY

      expect(answer("Asker", "go")).to eq("String")
    end

    it "does not take a subclass's method for what the parent's alias names" do
      open_file(<<~RUBY)
        class Base
          def size = unheard_of
          alias original_size size
        end
        class Wide < Base
          def size = :wide
        end
        class Asker
          def go = Wide.new.original_size
          def wide = Wide.new.size
        end
      RUBY

      expect([answer("Asker", "go"), answer("Asker", "wide")]).to eq(%w[Unknown Symbol])
    end
  end

  describe "a stack that runs out" do
    it "costs a request its answer and not the session" do
      allow(server).to receive(:hover_result) { exhausted }

      server.send(:dispatch, jsonrpc: "2.0", id: 7, method: "textDocument/hover",
                             params: { textDocument: { uri: uri }, position: { line: 0, character: 0 } })

      expect(output.string).to include('"id":7').and include("internal error")
      expect(log.string).to include("SystemStackError")
    end

    it "costs an open file its findings and not the session" do
      allow(server.instance_variable_get(:@diagnostics_engine)).to receive(:analyze) { exhausted }

      open_file("x = 1\n")
      server.send(:drain_settled_analyses)
      expect(log.string).to include("SystemStackError")
    end

    it "costs the workspace pass one file and not the rest" do
      published = []
      %w[a b].each { |name| File.write(File.join(root, "#{name}.rb"), "x = 1\n") }
      pass = Ovallsp::WorkspaceDiagnostics.new(
        analyze: ->(document) { document.uri.end_with?("a.rb") ? exhausted : [[], 1] },
        publish: ->(uri, _findings, **) { published << File.basename(uri) },
        open_in_buffer: ->(_uri) { false }, logger: Ovallsp::Logger.new(io: log)
      )

      pass.run(%w[a b].map { |name| Ovallsp::UriUtil.from_path(File.join(root, "#{name}.rb")) }, pass.begin_pass)

      expect(published).to eq(["b.rb"])
    end

    it "costs an expression its type and not the types around it" do
      document = Ovallsp::TextDocument.new(uri: uri, text: "def a = 1.deep\ndef b = 1\n", version: 1, language_id: "ruby")
      stack = Ovallsp::AnalysisStack.build(signatures: AnalysisStackHelper.shared_signatures)
      allow_any_instance_of(Ovallsp::Inference::Evaluator).to receive(:eval_call) { exhausted }
      analysis = stack.local_inferencer.analysis_of(document)

      expect(analysis.type_at(12).to_s).to eq("Unknown")
      expect(analysis.type_at(document.text.index("1\n")).to_s).to eq("Integer")
      expect(analysis.failures.map(&:class)).to eq([SystemStackError])
    end

    it "does not end the shutdown of what else is running" do
      tasks = Ovallsp::BackgroundTasks.new(shutdown_timeout: 1)
      thread = Thread.new do
        Thread.current.report_on_exception = false
        exhausted
      end
      tasks.track_thread(thread)

      expect { tasks.shutdown }.not_to raise_error
    end
  end
end
