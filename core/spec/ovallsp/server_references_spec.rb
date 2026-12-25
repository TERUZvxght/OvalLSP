# frozen_string_literal: true

require "stringio"
require "tmpdir"
require "fileutils"

RSpec.describe "Ovallsp::Server textDocument/references (Task 014)" do
  let(:output) { StringIO.new }
  let(:logger) { instance_double(Ovallsp::Logger, info: nil, warn: nil, error: nil) }

  def frame(hash)
    json = JSON.generate(hash)
    "Content-Length: #{json.bytesize}\r\n\r\n#{json}"
  end

  def build_server(input_string)
    Ovallsp::Server.new(input: StringIO.new(input_string), output: output, logger: logger)
  end

  def sent_messages
    output.rewind
    reader = Ovallsp::IO::FramedReader.new(output)
    messages = []
    loop { messages << reader.read_message }
  rescue Ovallsp::IO::FramedReader::EOF
    messages.reject { |m| m[:method] == "textDocument/publishDiagnostics" }
  end

  def did_open(uri, text)
    frame(
      jsonrpc: "2.0", method: "textDocument/didOpen",
      params: { textDocument: { uri: uri, text: text, version: 1, languageId: "ruby" } }
    )
  end

  it "finds every call to a method, resolved through its receiver's type" do
    source = "class Widget\n  def build\n  end\nend\n\nw1 = Widget.new\nw1.build\nw2 = Widget.new\nw2.build\n"
    input =
      did_open("file:///a.rb", source) +
      frame(
        jsonrpc: "2.0", id: 1, method: "textDocument/references",
        params: { textDocument: { uri: "file:///a.rb" }, position: { line: 1, character: 6 } }
      ) +
      frame(jsonrpc: "2.0", method: "exit", params: nil)

    build_server(input).run

    result = sent_messages.first[:result]
    lines = result.map { |loc| loc[:range][:start][:line] }
    expect(lines).to contain_exactly(6, 8)
  end

  it "finds a local variable's references, and does not confuse it with a same-named local in a different method" do
    source = "def a\n  x = 1\n  x\nend\n\ndef b\n  x = 2\n  x\nend\n"
    input =
      did_open("file:///a.rb", source) +
      frame(
        jsonrpc: "2.0", id: 1, method: "textDocument/references",
        params: { textDocument: { uri: "file:///a.rb" }, position: { line: 2, character: 2 } }
      ) +
      frame(jsonrpc: "2.0", method: "exit", params: nil)

    build_server(input).run

    result = sent_messages.first[:result]
    lines = result.map { |loc| loc[:range][:start][:line] }
    expect(lines).to contain_exactly(1, 2) # only scope `a`'s `x`, never scope `b`'s
  end

  it "finds references across multiple files" do
    input =
      did_open("file:///widget.rb", "class Widget\n  def build\n  end\nend\n") +
      did_open("file:///user.rb", "Widget.new.build\n") +
      frame(
        jsonrpc: "2.0", id: 1, method: "textDocument/references",
        params: { textDocument: { uri: "file:///widget.rb" }, position: { line: 1, character: 6 } }
      ) +
      frame(jsonrpc: "2.0", method: "exit", params: nil)

    build_server(input).run

    result = sent_messages.first[:result]
    expect(result.map { |loc| loc[:uri] }).to contain_exactly("file:///user.rb")
  end

  it "re-resolves an earlier callsite when its declaration is indexed later" do
    input =
      did_open("file:///user.rb", "Widget.new.build\n") +
      did_open("file:///widget.rb", "class Widget\n  def build\n  end\nend\n") +
      frame(
        jsonrpc: "2.0", id: 1, method: "textDocument/references",
        params: { textDocument: { uri: "file:///widget.rb" }, position: { line: 1, character: 6 } }
      ) +
      frame(jsonrpc: "2.0", method: "exit", params: nil)

    build_server(input).run

    expect(sent_messages.first[:result].map { |loc| loc[:uri] }).to contain_exactly("file:///user.rb")
  end

  it "removes a file's references once it's closed and reverted, or deleted" do
    input =
      did_open("file:///widget.rb", "class Widget\n  def build\n  end\nend\n") +
      did_open("file:///user.rb", "Widget.new.build\n") +
      frame(jsonrpc: "2.0", method: "textDocument/didClose", params: { textDocument: { uri: "file:///user.rb" } }) +
      frame(
        jsonrpc: "2.0", method: "workspace/didChangeWatchedFiles",
        params: { changes: [{ uri: "file:///user.rb", type: 3 }] } # 3 = Deleted
      ) +
      frame(
        jsonrpc: "2.0", id: 1, method: "textDocument/references",
        params: { textDocument: { uri: "file:///widget.rb" }, position: { line: 1, character: 6 } }
      ) +
      frame(jsonrpc: "2.0", method: "exit", params: nil)

    build_server(input).run

    expect(sent_messages.first[:result]).to eq([])
  end

  it "keeps an open buffer authoritative when a disk deletion notification arrives" do
    input =
      did_open("file:///widget.rb", "class Widget\n  def build\n  end\nend\n") +
      did_open("file:///user.rb", "Widget.new.build\n") +
      frame(
        jsonrpc: "2.0", method: "workspace/didChangeWatchedFiles",
        params: { changes: [{ uri: "file:///user.rb", type: 3 }] }
      ) +
      frame(
        jsonrpc: "2.0", id: 1, method: "textDocument/references",
        params: { textDocument: { uri: "file:///widget.rb" }, position: { line: 1, character: 6 } }
      ) +
      frame(jsonrpc: "2.0", method: "exit", params: nil)

    build_server(input).run

    expect(sent_messages.first[:result].map { |entry| entry[:uri] }).to eq(["file:///user.rb"])
  end

  it "returns [] for a position with no reference candidate under the cursor" do
    input =
      did_open("file:///a.rb", "  \n") +
      frame(
        jsonrpc: "2.0", id: 1, method: "textDocument/references",
        params: { textDocument: { uri: "file:///a.rb" }, position: { line: 0, character: 1 } }
      ) +
      frame(jsonrpc: "2.0", method: "exit", params: nil)

    build_server(input).run

    expect(sent_messages.first[:result]).to eq([])
  end

  it "rebuilds references when a signature changes the receiver type" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "sig"))
      signature_path = File.join(root, "sig", "factory.rbs")
      File.write(signature_path, "class Widget\nend\nclass Gadget\nend\nclass Factory\n  def item: () -> Widget\nend\n")
      server = Ovallsp::Server.new(
        input: StringIO.new(""), output: output, logger: logger, workspace_root: root
      )
      sources = {
        "file:///types.rb" => "class Widget\n  def build; end\nend\nclass Gadget\n  def build; end\nend\nclass Factory\n  def item; end\nend\n",
        "file:///user.rb" => "Factory.new.item.build\n"
      }
      sources.each do |uri, text|
        document = server.instance_variable_get(:@document_store).open(
          uri: uri, text: text, version: 1, language_id: "ruby"
        )
        server.send(:reindex, document)
      end
      widget_params = {
        textDocument: { uri: "file:///types.rb" }, position: { line: 1, character: 6 }
      }
      gadget_params = {
        textDocument: { uri: "file:///types.rb" }, position: { line: 4, character: 6 }
      }
      expect(server.send(:references_result, widget_params).map { |entry| entry[:uri] }).to eq(["file:///user.rb"])

      File.write(signature_path, "class Widget\nend\nclass Gadget\nend\nclass Factory\n  def item: () -> Gadget\nend\n")
      server.send(
        :handle_did_change_watched_files,
        { changes: [{ uri: Ovallsp::UriUtil.from_path(signature_path), type: 2 }] }
      )

      expect(server.send(:references_result, widget_params)).to be_empty
      expect(server.send(:references_result, gadget_params).map { |entry| entry[:uri] }).to eq(["file:///user.rb"])
    end
  end

  # Deliberately white-box, because the contract it pins has no smaller
  # end-to-end expression: `refresh_models`/`refresh_routes` do NOT call
  # `mark_reference_index_dirty`, precisely because they run off the
  # dispatch thread; they rely on this generation vector noticing their
  # commit on the next query instead. Only the signature source is
  # covered by the spec above, so three of the six entries could be
  # deleted with the whole suite still green -- and a model refresh that
  # retargets an association would then serve references resolved
  # against the old model forever.
  it "counts a model, route or observation change as a reason to rebuild references" do
    server = build_server("")
    generation_of = -> { server.send(:reference_semantic_generation) }

    before_model = generation_of.call
    server.instance_variable_get(:@model_registry).register_from_agent_response(
      "User", { tableName: "users", partial: false, columns: [], associations: [] }
    )
    expect(generation_of.call).not_to eq(before_model)

    before_routes = generation_of.call
    server.instance_variable_get(:@route_registry).replace([])
    expect(generation_of.call).not_to eq(before_routes)

    before_observations = generation_of.call
    server.instance_variable_get(:@observation_store).replace_run([])
    expect(generation_of.call).not_to eq(before_observations)
  end

  # Resolution runs *outside* the state lock, so a model/route/signature
  # commit can land while it is in flight. The dirty token alone does not
  # notice that: those refreshes deliberately never touch it. Without the
  # commit-side generation compare, the build resolved against the old
  # semantics would be installed and then marked current, so the stale
  # references would survive until something else dirtied the index.
  it "discards a reference build whose semantic inputs changed while it was resolving" do
    server = build_server("")
    document = server.instance_variable_get(:@document_store).open(
      uri: "file:///user.rb", text: "Widget.new.build\n", version: 1, language_id: "ruby"
    )
    server.send(:reindex, document)

    resolver = server.instance_variable_get(:@reference_resolver)
    passes = 0
    allow(resolver).to receive(:resolve).and_wrap_original do |original, *args, **kwargs|
      passes += 1
      if passes == 1
        # A model refresh commits mid-resolution, once.
        server.instance_variable_get(:@model_registry).register_from_agent_response(
          "User", { tableName: "users", partial: false, columns: [], associations: [] }
        )
      end
      original.call(*args, **kwargs)
    end

    server.instance_variable_get(:@reference_index).references(
      Ovallsp::Index::SymbolId.new(kind: :instance_method, owner: "::Widget", name: "build", discriminator: nil)
    )

    expect(passes).to be >= 2
  end

  it "reads only the files that write the name, or an alias of it" do
    server = build_server("")
    {
      "file:///widget.rb" => "class Widget\n  def build\n  end\n  alias make build\nend\n",
      "file:///alias.rb" => "Widget.new.make\n", "file:///other.rb" => "Widget.new.freeze\n"
    }.each do |uri, text|
      server.send(:reindex, server.instance_variable_get(:@document_store).open(uri: uri, text: text, version: 1, language_id: "ruby"))
    end
    read = []
    allow(server.instance_variable_get(:@reference_resolver)).to receive(:resolve).and_wrap_original do |original, *args, **kwargs|
      read << kwargs[:uri]
      original.call(*args, **kwargs)
    end
    found = server.instance_variable_get(:@reference_index).references(
      Ovallsp::Index::SymbolId.new(kind: :instance_method, owner: "::Widget", name: "build", discriminator: nil)
    )

    expect(found.map(&:uri)).to contain_exactly("file:///widget.rb", "file:///alias.rb")
    expect(read).not_to include("file:///other.rb")
  end

  it "clears a URI's old reference contribution when rebuilding that URI fails" do
    server = build_server("")
    {
      "file:///widget.rb" => "class Widget\n  def build\n  end\nend\n",
      "file:///user.rb" => "Widget.new.build\n"
    }.each do |uri, text|
      document = server.instance_variable_get(:@document_store).open(
        uri: uri, text: text, version: 1, language_id: "ruby"
      )
      server.send(:reindex, document)
    end
    params = {
      textDocument: { uri: "file:///widget.rb" }, position: { line: 1, character: 6 }
    }
    expect(server.send(:references_result, params)).not_to be_empty

    resolver = server.instance_variable_get(:@reference_resolver)
    allow(resolver).to receive(:resolve).and_raise("resolver failed")
    server.send(:mark_reference_index_dirty)

    expect(server.send(:references_result, params)).to be_empty
  end

  # `024.241`. Three spellings of "the symbol under the cursor" lived in
  # Server, and only the one Rename reads applied the name-range rule.
  # References read a spelling that took a declaration's *whole* range,
  # and a `def`'s recorded range spans its body -- so a caret on a word
  # inside a comment, on a bare literal, or on the closing keyword all
  # answered the enclosing method's call sites, while
  # `textDocument/prepareRename` at the same three positions already
  # answered nil. The judgement was written down at `#declaration_named_at`
  # and had simply not reached this handler.
  #
  # The fixture is chosen so each position has a *different* right answer
  # from the wrong one: `build` has two call sites in another file, so
  # "declines" and "answers" are two and zero, not both empty.
  describe "the caret must be on a name, not merely inside a declaration" do
    let(:widget_source) { "class Widget\n  def build\n    # a plain comment\n    42\n  end\nend\n" }
    let(:user_source) { "w1 = Widget.new\nw1.build\nw2 = Widget.new\nw2.build\n" }

    def references_at(uri, line, character)
      server = build_server("")
      { "file:///widget.rb" => widget_source, "file:///user.rb" => user_source }.each do |doc_uri, text|
        document = server.instance_variable_get(:@document_store).open(
          uri: doc_uri, text: text, version: 1, language_id: "ruby"
        )
        server.send(:reindex, document)
      end
      server.send(
        :references_result,
        { textDocument: { uri: uri }, position: { line: line, character: character } }
      ).map { |entry| [entry[:uri], entry[:range][:start][:line]] }
    end

    # The two call sites every "still answers" control below expects.
    let(:both_call_sites) { [["file:///user.rb", 1], ["file:///user.rb", 3]] }

    it "answers nothing from a word inside a comment in the method's body" do
      expect(references_at("file:///widget.rb", 2, 10)).to be_empty
    end

    it "answers nothing from a bare literal in the method's body" do
      expect(references_at("file:///widget.rb", 3, 4)).to be_empty
    end

    it "answers nothing from the method's closing keyword" do
      expect(references_at("file:///widget.rb", 4, 4)).to be_empty
    end

    it "answers nothing from the `def` keyword itself" do
      expect(references_at("file:///widget.rb", 1, 2)).to be_empty
    end

    # The controls. A fix that made the engine decline wholesale would
    # pass every example above and fail all three of these.
    it "still answers both call sites with the caret on the method's own name" do
      expect(references_at("file:///widget.rb", 1, 8)).to contain_exactly(*both_call_sites)
    end

    it "still answers both call sites with the caret on a call site" do
      expect(references_at("file:///user.rb", 1, 4)).to contain_exactly(*both_call_sites)
    end

    it "still answers with the caret on the class's own name" do
      expect(references_at("file:///widget.rb", 0, 8)).to contain_exactly(
        ["file:///user.rb", 0], ["file:///user.rb", 2]
      )
    end

    # Decided deliberately, and recorded in the register entry: the
    # `class` keyword loses its two answers, for the same reason the
    # `def` keyword loses its two. Both are the caret sitting next to a
    # name rather than on it, both are refused by prepareRename already,
    # and a References that answered where Rename refuses is the
    # disagreement this change exists to remove. The control directly
    # above is what keeps this from being a wholesale decline.
    it "answers nothing from the `class` keyword, where prepareRename already refuses" do
      server = build_server("")
      { "file:///widget.rb" => widget_source, "file:///user.rb" => user_source }.each do |doc_uri, text|
        document = server.instance_variable_get(:@document_store).open(
          uri: doc_uri, text: text, version: 1, language_id: "ruby"
        )
        server.send(:reindex, document)
      end
      params = { textDocument: { uri: "file:///widget.rb" }, position: { line: 0, character: 2 } }

      expect(server.send(:prepare_rename_result, params)).to be_nil
      expect(server.send(:references_result, params)).to be_empty
    end
  end
end
