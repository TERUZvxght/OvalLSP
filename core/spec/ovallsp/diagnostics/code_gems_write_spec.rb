# frozen_string_literal: true

# Shapes that installed gems are written in and that were once reported,
# each cut down to the lines that matter, beside the mistake of the same
# shape that still has to be.
RSpec.describe "diagnostics on the code gems are written in" do
  def reports(source)
    stack = build_analysis_stack
    stack.method_resolver.library_state = :complete
    document = Ovallsp::TextDocument.new(uri: "file:///main.rb", text: source, version: 1, language_id: "ruby")
    stack.replace_file(Ovallsp::ParserService.new.summarize(document))
    findings = Ovallsp::Diagnostics::Engine.new.analyze(
      document: document, severities: {},
      semantic_context: stack.semantic_context(route_registry: Ovallsp::Routes::RouteRegistry.new)
    )
    findings.map(&:message)
  end

  {
    "a module calling what its includer has, under a name Kernel has too" => <<~'SOURCE',
      module Querying
        def order(by) = spawn.order!(by)
      end
      module Spawning
        def spawn = clone
      end
      class Relation
        include Querying
        include Spawning
        def order!(by) = self
      end
    SOURCE
    "methods defined on a class from outside it" => <<~'SOURCE',
      Thread.attr_accessor :request_id
      Thread.current.request_id
      class Order
      end
      Order.attr_reader :total
      Order.new.total
      Order.define_method(:tax) { |rate| rate }
      Order.new.tax(1)
      Order.define_singleton_method(:recent) { 1 }
      Order.recent
      Order.singleton_class.attr_accessor :table
      Order.table = "orders"
    SOURCE
    "a file opened with `open`, which the signature calls an IO" => <<~'SOURCE',
      class Lock
        def initialize(path) = @file = open(path, "w")
        def take = @file.flock(File::LOCK_EX)
      end
      open("a") { |file| file.flock(File::LOCK_SH) }
    SOURCE
    "names defined from outside that cannot be read" => <<~'SOURCE',
      class Order
      end
      NAMES = %i[total tax]
      Order.attr_accessor(*NAMES)
      Order.new.total
    SOURCE
    "source evaluated into a class from outside it" => <<~'SOURCE',
      class Order
      end
      Order.class_eval "def total = 1"
      Order.new.total
    SOURCE
    "a module mixed into a singleton class from outside" => <<~'SOURCE',
      module Finders
        def recent = 1
      end
      class Order
      end
      Order.singleton_class.prepend(Finders)
      Order.recent
    SOURCE
    "delegation written in class << self" => <<~'SOURCE',
      class Registry
        class << self
          delegate :start, :collect?, to: :instance

          private
            def instance = @instance ||= new
        end
        def start = 1
        def collect? = true
      end
      Registry.start
      Registry.collect?
    SOURCE
    "a macro given names one at a time" => <<~'SOURCE',
      class Context
        NAMES = %i[key cipher]
        NAMES.each { |name| attr_accessor name }
      end
      Context.new.cipher
    SOURCE
    "a macro given some names it can be read and some it cannot" => <<~'SOURCE',
      class Context
        NAMES = %i[key cipher]
        attr_accessor :salt, *NAMES
      end
      Context.new.cipher
    SOURCE
    "a module that extends itself with what it includes" => <<~'SOURCE',
      module Serializer
        def dump(value) = value
      end
      module CacheSerializer
        include Serializer
        extend self
      end
      CacheSerializer.dump(1)
    SOURCE
    "another name for a method of Ruby's" => <<~'SOURCE',
      class Controller
        def process(name) = send_action(name)
        alias send_action send
        alias_method :copy, :dup
      end
      Controller.new.copy.process(:x)
    SOURCE
    "a method there to be overridden" => <<~'SOURCE',
      class Command
        def options = nil
        def go = options.fetch(:a)
        def rest; end
        def last = rest.fetch(:b)
      end
    SOURCE
    "a class whose member is a class it is asked to be" => <<~'SOURCE',
      class Endpoint
        def app = self
        def rack_app = app
        def engine? = rack_app.is_a?(Class) && rack_app < String
      end
    SOURCE
    "a global asked its class" => <<~'SOURCE',
      warn "x" if $! && !($!.is_a?(SystemExit) && $!.success?)
    SOURCE
    "a method RubyGems adds to every object" => <<~'SOURCE',
      class Driver
        def go = gem("selenium-webdriver")
      end
    SOURCE
    "a lambda some other object runs" => <<~'SOURCE',
      class Post
        def touch_later(at) = at
      end
      class Builder
        def callback = lambda { |record| touch_later(record) }
        def scope = ->(at) { touch_later(at) }
      end
    SOURCE
    "a class made inside a method" => <<~'SOURCE',
      class Builder
        def join_model
          Class.new(StandardError) {
            class << self
              attr_accessor :left
            end
            def self.compute(name) = left.compute(name)
            def self.add = belongs_to(1)
            def label = joined_name
          }
        end
      end
    SOURCE
    "a module made by a call" => <<~'SOURCE',
      Named = Module.new do
        def shout = title.upcase
      end
    SOURCE
    "an instance variable somebody else also assigns" => <<~'SOURCE',
      class NullPool
      end
      class Adapter
        attr_reader :pool
        def pool=(value)
          return if value.eql?(@pool)
          @pool = value
        end
        def initialize
          @pool = NullPool.new
        end
        def role = @pool.role
      end
    SOURCE
    "a method under a name Kernel has, that answers something unknown" => <<~'SOURCE',
      module Documents
        def self.load(text) = ::YAML.unsafe_load(text)
      end
      Documents.load("x").delete("headers")
    SOURCE
    "an object extended with a module" => <<~'SOURCE',
      module Browser
        def version = 1
      end
      list = [1]
      list.extend(Browser)
      list.version
      agent = [1].extend(Browser)
      agent.version
      def agent.name = "x"
      agent.name
    SOURCE
    "what is tested for its class before it is used" => <<~'SOURCE',
      class Address
        def to = "x"
        def list
          case to
          when Array then to.join(",")
          end
        end
      end
    SOURCE
    "arguments Ruby takes beyond what is declared" => <<~'SOURCE',
      require "socket"
      require "pathname"
      Socket.tcp("127.0.0.1", "80")
      Pathname.new(File.open("x"))
      File.join(["a", "b"])
      ENV.replace(ENV)
    SOURCE
    "an array taken apart that may have been nil" => <<~'SOURCE',
      class Source
        def lines(empty)
          return nil if empty
          [1, 2, ["a"]]
        end
        def go
          first, last, text = *lines(false)
          puts first + 1
        end
      end
    SOURCE
    "a block given what either of two things yields" => <<~'SOURCE',
      class Video
        def side_data = @side_data ||= stream["side"] || {}
        def matrix = side_data.detect { |data| data["type"] == "Matrix" }
        def stream = JSON.parse("{}")
      end
    SOURCE
    "a constant set by name" => <<~'SOURCE',
      class Matcher
        def self.inherited(subclass)
          subclass.const_set(:INSTANCE, 1)
          super
        end
      end
      class AnyMatcher < Matcher
      end
      AnyMatcher::INSTANCE
      Object.const_set(:SESSION, 1)
      SESSION
    SOURCE
    "places filled in later" => <<~'SOURCE',
      class Slots
        def initialize
          @found = {}
          @found["x"] = nil
          @row = [nil, nil]
        end
        def go(name) = @found[name].upcase
        def first = @row.first.upcase
      end
    SOURCE
    "a class that is a Struct of members named elsewhere" => <<~'SOURCE',
      class Fetched < Struct
        def body = attributes["BODY"]
      end
    SOURCE
    "asking which Ruby this is" => <<~'SOURCE',
      Integer(JRUBY_VERSION.to_i) if RUBY_ENGINE == "jruby"
    SOURCE
    "a class of RubyGems' that is reopened" => <<~'SOURCE',
      module Gem
        class Version
          def major = segments.first
        end
        class Dependency
          def none? = requirement.none?
        end
      end
      class Wanted < Gem::Dependency
      end
      Wanted.new("rake").requirement
      Gem::Dependency.new("rake", "1")
      Gem::Package::DigestIO
    SOURCE
  }.each do |description, source|
    it "says nothing about #{description}" do
      expect(reports(source)).to eq([])
    end
  end

  it "says only that the constant is unknown about a call on it" do
    source = <<~'SOURCE'
      module Rack
        module XPath
        end
      end
      XPath.attr(:id).equals(1)
    SOURCE

    expect(reports(source)).to eq(["cannot resolve constant `XPath`"])
  end

  {
    "a name nothing at all defines, in a lambda" => [<<~'SOURCE', "`toch_later`"],
      class Builder
        def callback = lambda { |record| toch_later(record) }
      end
    SOURCE
    "a method missing from a class others define methods on" => [<<~'SOURCE', "`totl`"],
      class Order
      end
      Order.attr_reader :total
      Order.new.totl
    SOURCE
    "a method missing from what is delegated on a class" => [<<~'SOURCE', "`strat`"],
      class Registry
        class << self
          delegate :start, to: :instance
        end
      end
      Registry.strat
    SOURCE
    "an instance variable's method, in the method that is read first" => [<<~'SOURCE', "`rol`"],
      class Pool
        def role = 1
      end
      class Adapter
        def initialize
          @pool = Pool.new
        end
        def role = @pool.rol
        def reset
          return if @pool.role
          @pool = Pool.new
        end
      end
    SOURCE
    "a constant nothing sets" => [<<~'SOURCE', "`SESION`"],
      Object.const_set(:SESSION, 1)
      SESION
    SOURCE
    "a method missing from a class made by a call" => [<<~'SOURCE', "`nmae`"],
      Point = Struct.new(:name) do
        def shout = nmae
      end
    SOURCE
  }.each do |description, (source, named)|
    it "reports #{description}" do
      expect(reports(source)).to contain_exactly(include(named))
    end
  end
end
