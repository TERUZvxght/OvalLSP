# frozen_string_literal: true

# Reads gems in a process of its own, so that parsing thousands of files
# does not hold the interpreter lock the editor's requests need.
#
#     ruby worker.rb <cache root>    name, version and path of a gem on each
#                                    input line, separated by tabs
#
# prints each gem's name as soon as the store holds it.

require_relative "../../ovallsp/version"
require_relative "../index/symbol_id"
require_relative "bundle"
require_relative "gem_reader"
require_relative "store"

$stdout.sync = true
store = Ovallsp::Library::Store.new(cache_root: ARGV.fetch(0))

$stdin.each_line(chomp: true) do |line|
  name, version, path = line.split("\t", 3)
  gem = Ovallsp::Library::InstalledGem.new(name: name, version: version, path: path)
  store.save(gem, Ovallsp::Library::GemReader.read(path)) unless store.include?(gem)
  puts name
rescue StandardError => e
  # This gem stays unread, which its absence from the output says.
  warn "#{name}: #{e.class}: #{e.message}"
end
