# frozen_string_literal: true

require "stringio"

# Asks a server about a place in a file, written in the file itself: `|>`
# stands where the cursor is. The everyday fixture is open beside it.
module CursorRequests
  SHOP_URI = "file:///shop.rb"
  MAIN_URI = "file:///main.rb"
  CURSOR = "|>"

  def shop_source = File.read(File.expand_path("../fixtures/everyday/shop.rb", __dir__))

  def server
    @server ||= Ovallsp::Server.new(input: StringIO.new(""), output: output, logger: Ovallsp::Logger.new(io: StringIO.new))
                               .tap { |started| open_file(started, SHOP_URI, shop_source) }
  end

  def output = @output ||= StringIO.new

  # What the editor was last told about a file, computed afresh.
  def reported(uri)
    server.send(:publish_diagnostics, server.instance_variable_get(:@document_store).fetch(uri: uri))
    reader = Ovallsp::IO::FramedReader.new(StringIO.new(output.string))
    sent = []
    loop { sent << reader.read_message }
  rescue Ovallsp::IO::FramedReader::EOF
    sent.reverse.find { |message| message.dig(:params, :uri) == uri && message[:params][:diagnostics] }
        .dig(:params, :diagnostics).map { |found| found[:message] }
  end

  def open_file(started, uri, text)
    started.send(:dispatch, { method: "textDocument/didOpen",
                              params: { textDocument: { uri: uri, text: text, version: 1, languageId: "ruby" } } })
  end

  def request(method, source, uri: MAIN_URI, **params)
    before, after = source.split(CURSOR, 2)
    open_file(server, uri, before + after.to_s)
    server.send(method, params.merge(
                          textDocument: { uri: uri },
                          position: { line: before.count("\n"), character: before[/[^\n]*\z/].length }
                        ))
  end

  # `main.rb:3` for each place: the file, and the line counted from one.
  def places(locations)
    locations.map { |location| "#{File.basename(location[:uri])}:#{location[:range][:start][:line] + 1}" }
  end

  def shop_line(text) = "shop.rb:#{shop_source.lines.index { |line| line.include?(text) } + 1}"
end

RSpec.configure { |config| config.include CursorRequests, :cursor }
