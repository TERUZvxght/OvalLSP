# frozen_string_literal: true

# What was reported on rubocop, sequel, haml, liquid and csv's users, and
# runs: each source is the shape of one such report, with its names changed.
RSpec.describe "diagnostics on projects nobody had opened" do
  def messages(*sources)
    stack = build_analysis_stack
    stack.method_resolver.library_state = :complete
    documents = sources.each_with_index.map do |text, at|
      Ovallsp::TextDocument.new(uri: "file:///f#{at}.rb", text: text, version: 1, language_id: "ruby")
    end
    documents.each { |document| stack.replace_file(Ovallsp::ParserService.new.summarize(document)) }
    context = stack.semantic_context(route_registry: Ovallsp::Routes::RouteRegistry.new)
    documents.flat_map { |document| Ovallsp::Diagnostics::Engine.new.analyze(document: document, semantic_context: context) }
             .map(&:message)
  end

  {
    "what `class << self` includes" => [<<~'SOURCE'],
      module Ranges
        private

        def widen(range) = range
      end
      class Corrector
        class << self
          include Ranges

          def correct(range) = widen(range)
        end
      end
    SOURCE
    "what is mixed into a class by another name" => ["module Lint\n  module AST\n    class Source\n    end\n  end\nend\n", <<~'ALIASED', <<~'MIXED', <<~'SOURCE'],
      module Lint
        Source = AST::Source
      end
    ALIASED
      module Lint
        module Ext
          attr_accessor :config
        end
      end
      Lint::Source.include Lint::Ext
    MIXED
      Lint::Source.new.config = 1
      Lint::AST::Source.new.config
    SOURCE
    "a variable another method fills in" => [<<~'SOURCE'],
      class Reader
        def call
          @buffer = nil
          open_buffer
          @buffer << "line"
        end

        def open_buffer = @buffer = +""
      end
    SOURCE
    "a field added to a hash after it was written" => [<<~'SOURCE'],
      class Table
        def indexes
          found = {}
          names { |name| found[name] = { unique: name == "id" } }
          found.each { |name, index| index[:columns] = [name] }
          found
        end

        def names = yield("id")
        def wide = indexes.select { |_, index| index[:columns].length > 1 }
      end
    SOURCE
    "what a list with an object gathers" => [<<~'SOURCE'],
      class Scopes
        def all
          stack.reverse_each.with_object([]) do |scope, found|
            found.concat(scope.variables)
            break found unless scope.open?
          end
        end

        def stack = @stack ||= []
        def names = all.map { |variable| variable.name }
        def numbered = stack.reverse_each.with_index { |scope, _| scope.close }.each { |scope| scope.name }
      end
    SOURCE
    "a class only opened where it is defined" => ["if defined?(Wrapped)\n  class Wrapped\n    def op = 1\n  end\nend\n", "Wrapped.new(1).size\n"],
    "an alias in front of what is included" => [<<~'SOURCE'],
      module Pragmas
        def timeout = 1
        def timeout=(value)
        end
      end
      class Base
        include Pragmas
        alias_method :timeout, :timeout=
      end
      Base.new.timeout(5)
    SOURCE
    "`p` in a block that runs as something else" => ["def keys = where { p[:owner] }\ndef where(&block) = Object.new.instance_exec(&block)\n"],
    "a row read with headers" => ["require 'csv'\nCSV.parse_line('a,b', headers: true).to_hash\n"],
    "a loaded gem's specification" => ["Gem.loaded_specs['rake'].metadata['homepage']\n"],
    "a list of requirements" => ["Gem::Requirement.new(['>= 1', '< 2'])\nGem::Requirement.create(['> 1'])\n"],
    "a number written to a file" => ["require 'pathname'\nPathname.new('pid').write(Process.pid)\n"],
    "a day and a part of one" => ["require 'date'\nDateTime.jd(2.5)\nDateTime.civil(2000, 1, 1, 0, 0, 0, Rational(3600, 86_400))\n"],
    "a method kept under another name before it was replaced" => [<<~'SOURCE'],
      class Base
        def weigh(other) = other.size
      end
      class Scale < Base
        def weigh_or_nil(other)
          weigh_plainly(other)
          nil
        end
        alias_method :weigh_plainly, :weigh
        alias_method :weigh, :weigh_or_nil
      end
      Scale.new.weigh_plainly("a") < 0
    SOURCE
    "a path expanded from another" => ["require 'pathname'\nPathname.new('a').expand_path(Pathname.new('b'))\n"],
    "an attribute something else assigns" => ["module Nobody\nend\n", <<~'HOLDER', "Settings.new.world = [1]\n"],
      class Settings
        attr_accessor :world

        def initialize = @world = Nobody
        def go = world.first
        def direct = @world.first
      end
    HOLDER
    "an object that extends itself as it goes" => [<<~'SOURCE'],
      class Alone
        def after_fork = nil
        def many! = extend(Several)
      end
      module Several
        def after_fork(child: true) = child
        def lock = 1
      end
      Alone.new.after_fork(child: true)
      Alone.new.lock
    SOURCE
    "a constant of what the class of a class has in front of it" => [<<~'SOURCE'],
      module Outer
        module Forking
          module Daemons
          end
        end
        module ::Process
          class << self
            prepend Forking
            prepend Daemons
          end
        end
      end
    SOURCE
    "a constant given to a module by its path, and read there" => [<<~'SOURCE'],
      module Sequel
        module SQL
          module Constants
          end
        end
        SQL::Constants::OLD = 1
        SQL::Constants::LAZY ||= 2
        SQL::Constants::OLD
        module SQL::Constants
          [OLD, LAZY]
        end
      end
    SOURCE
    "what only JRuby gives a String" => ["String.from_java_bytes(1)\n[1].to_java(:string)\n"]
  }.each do |description, sources|
    it "says nothing about #{description}" do
      expect(messages(*sources)).to eq([])
    end
  end

  it "says only once that a constant is nowhere, whoever else has one of that name" do
    expect(messages("module Cop\n  module RSpec\n  end\nend\n", "RSpec.configure\n")).to eq(["cannot resolve constant `RSpec`"])
  end

  {
    "nil where nothing else is assigned" => ["class Reader\n  def call\n    @buffer = nil\n    @buffer << 'a'\n  end\nend\n", "`<<`"],
    "a method an attribute nobody else assigns does not have" => ["class Settings\n  attr_accessor :world\n  def initialize = @world = [1]\n  def go = world.frist\nend\n", "`frist`"],
    "the rest of a class that has an attribute something else assigns" =>
      ["class Settings\n  attr_accessor :world\n  def initialize = @world = nil\n  def go = [world].frist\n  def self.make = new.world = 1\nend\n", "`frist`"],
    "a name what is included does not have" => ["module Ranges\n  def widen = 1\nend\nclass Fix\n  class << self\n    include Ranges\n    def go = widned\n  end\nend\n", "widned"]
  }.each do |description, (source, named)|
    it "still reports #{description}" do
      expect(messages(source)).to contain_exactly(include(named))
    end
  end
end
