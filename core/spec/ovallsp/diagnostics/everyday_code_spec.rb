# frozen_string_literal: true

# Ordinary Ruby, the way people write it: the first table must produce
# nothing, and each entry of the second exactly the one report that names
# its mistake. `spec/fixtures/everyday/shop.rb` is the rest of the
# workspace, and every gem is accounted for.
RSpec.describe "diagnostics on everyday code" do
  SHOP = File.expand_path("../../fixtures/everyday/shop.rb", __dir__)

  def messages(source, severities: {})
    stack = build_analysis_stack
    stack.method_resolver.library_state = :complete
    shop = summarize(SHOP, File.read(SHOP)).last
    document, summary = summarize("/main.rb", source)
    [shop, summary].each { |file| stack.replace_file(file) }
    Ovallsp::Diagnostics::Engine.new.analyze(
      document: document, severities: severities,
      semantic_context: stack.semantic_context(route_registry: Ovallsp::Routes::RouteRegistry.new)
    ).map(&:message)
  end

  def summarize(path, text)
    document = Ovallsp::TextDocument.new(uri: "file://#{path}", text: text, version: 1, language_id: "ruby")
    [document, Ovallsp::ParserService.new.summarize(document)]
  end

  {
    "ordinary class" => <<~'SOURCE',
      class T
        attr_reader :a
        def initialize(a) = @a = a
        def go = a.to_s.upcase
        def z = puts(go)
      end
    SOURCE
    "Kernel's methods" => <<~'SOURCE',
      puts 1
      require 'set'
      printf('a')
      raise 'x' if rand > 1
      sleep 1
      at_exit { }
      $stdout.sync = true
    SOURCE
    "struct use" => <<~'SOURCE',
      p1 = Shop::Point.new(1, 2)
      p1.x
      p1.dist
      p1.to_a
      p1.x = 2
      p1 == p1
    SOURCE
    "data use" => <<~'SOURCE',
      c = Shop::Coord.new(lat: 1, lng: 2)
      c.lat
      c.with(lat: 2)
      c.to_h
    SOURCE
    "an Enumerable class" => <<~'SOURCE',
      c = Shop::Cart.new
      c.map { |x| x }
      c.to_a
      c.first
      c.sort_by(&:price)
      c.include?(1)
    SOURCE
    "an exception class" => <<~'SOURCE',
      class E < StandardError
        def initialize(msg = 'x') = super
      end
      begin
        raise E, 'a'
      rescue E => e
        puts e.message, e.full_message, e.backtrace
      end
    SOURCE
    "comparable" => <<~'SOURCE',
      class V
        include Comparable
        attr_reader :n
        def initialize(n) = @n = n
        def <=>(o) = n <=> o.n
      end
      V.new(1) > V.new(2)
      V.new(1).between?(V.new(1), V.new(2))
      V.new(1).clamp(V.new(1), V.new(2))
    SOURCE
    "singleton" => <<~'SOURCE',
      require 'singleton'
      class Z
        include Singleton
        def a = 1
      end
      Z.instance.a
    SOURCE
    "forwardable" => <<~'SOURCE',
      require 'forwardable'
      class Q
        extend Forwardable
        def_delegators :@a, :size, :<<
        def_delegator :@a, :first, :head
        def initialize = @a = []
      end
      Q.new.size
      Q.new.head
    SOURCE
    "a refinement" => <<~'SOURCE',
      module R
        refine String do
          def shout = upcase
        end
      end
      using R
      'a'.shout
    SOURCE
    "method_missing" => <<~'SOURCE',
      class M
        def method_missing(n, *a) = n
        def respond_to_missing?(*) = true
      end
      M.new.anything
    SOURCE
    "computed method names" => <<~'SOURCE',
      class M
        %w[a b].each { |n| define_method(n) { n } }
      end
      M.new.a
    SOURCE
    "a method defined by name" => <<~'SOURCE',
      class M
        define_method(:zed) { 1 }
      end
      M.new.zed
    SOURCE
    "openstruct" => <<~'SOURCE',
      require 'ostruct'
      o = OpenStruct.new(a: 1)
      o.a
      o.b = 2
    SOURCE
    "logger" => <<~'SOURCE',
      require 'logger'
      l = Logger.new($stdout)
      l.info('x')
      l.level = Logger::WARN
    SOURCE
    "json" => <<~'SOURCE',
      require 'json'
      JSON.parse('{}')['a']
      {a: 1}.to_json
      JSON.pretty_generate({})
    SOURCE
    "optparse" => <<~'SOURCE',
      require 'optparse'
      opts = {}
      OptionParser.new do |o|
        o.banner = 'x'
        o.on('-v') { |v| opts[:v] = v }
      end.parse!
    SOURCE
    "aliases" => <<~'SOURCE',
      class A1
        def a = 1
        alias b a
        alias_method :c, :a
      end
      A1.new.b
      A1.new.c
    SOURCE
    "nested" => <<~'SOURCE',
      class Outer
        class Inner
          def hi = 1
        end
        def go = Inner.new.hi
      end
    SOURCE
    "a private constructor" => <<~'SOURCE',
      class A2
        def self.make = new
        private_class_method :new
        def x = 1
      end
      A2.make.x
    SOURCE
    "every kind of parameter" => <<~'SOURCE',
      def k(a, b = 1, *c, d:, e: 2, **f, &g) = 1
      k(1, d: 2)
      k(1, 2, 3, 4, d: 2, z: 1) { }
      k(1, **{d: 1})
      k(*[1], d: 1)
    SOURCE
    "minitest" => <<~'SOURCE',
      require 'minitest/autorun'
      class FooTest < Minitest::Test
        def setup = @a = 1
        def test_a
          assert_equal 1, @a
          assert @a
        end
      end
    SOURCE
    "a method on one object" => <<~'SOURCE',
      o = Object.new
      def o.hi = 1
      o.hi
    SOURCE
    "class instance" => <<~'SOURCE',
      k = Class.new do
        def hi = 1
      end
      k.new.hi
    SOURCE
    "class methods a hook adds" => <<~'SOURCE',
      module Mx
        def self.included(b) = b.extend(CM)
        module CM
          def cm = 1
        end
      end
      class Uz
        include Mx
      end
      Uz.cm
    SOURCE
    "what every object answers" => <<~'SOURCE',
      class Iv
        def go
          instance_variable_get(:@a)
          send(:go)
          public_send(:go)
          respond_to?(:x)
          freeze
          dup.go
          tap { }
          hash
          object_id
          instance_of?(Iv)
          itself.go
        end
      end
    SOURCE
    "module calls" => <<~'SOURCE',
      Math.sqrt(1)
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
      GC.start
      ObjectSpace.each_object(Class) { }
      Kernel.exit
      Signal.trap('INT') { }
    SOURCE
  }.each do |description, source|
    it "says nothing about #{description}" do
      expect(messages(source)).to eq([])
    end
  end

  {
    "typo own" => [<<~'SOURCE', "lable"],
      Shop::Item.new('a').lable
    SOURCE
    "typo own cm" => [<<~'SOURCE', "fre"],
      Shop::Item.fre('a')
    SOURCE
    "typo self call" => [<<~'SOURCE', "helo"],
      class T
        def hello = 1
        def go = helo
      end
    SOURCE
    "typo self call arg" => [<<~'SOURCE', "helo"],
      class T
        def hello(a) = 1
        def go = helo(1)
      end
    SOURCE
    "typo self." => [<<~'SOURCE', "helo"],
      class T
        def hello = 1
        def go = self.helo
      end
    SOURCE
    "typo string" => [<<~'SOURCE', "upcas"],
      'a'.upcas
    SOURCE
    "typo var string" => [<<~'SOURCE', "upcas"],
      s = 'a'
      s.upcas
    SOURCE
    "typo array" => [<<~'SOURCE', "firts"],
      [1].firts
    SOURCE
    "typo int" => [<<~'SOURCE', "tims"],
      1.tims { }
    SOURCE
    "typo hash" => [<<~'SOURCE', "fech"],
      h = {a: 1}
      h.fech(:a)
    SOURCE
    "typo ret" => [<<~'SOURCE', "upcas"],
      Shop::Item.new('a').label.upcas
    SOURCE
    "typo const" => [<<~'SOURCE', "Itm"],
      Shop::Itm.new
    SOURCE
    "typo const2" => [<<~'SOURCE', "Stirng"],
      class T
        def go = Stirng.new
      end
    SOURCE
    "a misspelt local" => [<<~'SOURCE', "valeu"],
      def go
        value = 1
        valeu
      end
    SOURCE
    "a misspelt local in a script" => [<<~'SOURCE', "valeu"],
      value = 1
      puts valeu
    SOURCE
    "nil call" => [<<~'SOURCE', "upcase"],
      x = nil
      x.upcase
    SOURCE
    "a method that only ever returns nil" => [<<~'SOURCE', "upcase"],
      class T
        def go = warn("x")
        def z = go.upcase
      end
    SOURCE
    "too many" => [<<~'SOURCE', "takes"],
      Shop::Cart.new.total(1)
    SOURCE
    "too few" => [<<~'SOURCE', "takes"],
      Shop::Item.new('a').cheaper_than?
    SOURCE
    "new too few" => [<<~'SOURCE', "takes"],
      Shop::Item.new
    SOURCE
    "new too many" => [<<~'SOURCE', "takes"],
      Shop::Item.new(1, 2, 3)
    SOURCE
    "unknown kw" => [<<~'SOURCE', "prize"],
      Shop::Item.new('a', prize: 1)
    SOURCE
    "missing kw" => [<<~'SOURCE', "a"],
      def k(a:) = a
      k
    SOURCE
    "missing kw2" => [<<~'SOURCE', "a"],
      class T
        def k(a:) = a
        def z = k
      end
    SOURCE
    "core arity" => [<<~'SOURCE', "center"],
      'a'.center
    SOURCE
    "core arity2" => [<<~'SOURCE', "first"],
      [1].push(1).first(1, 2)
    SOURCE
    "core argtype" => [<<~'SOURCE', "center"],
      'a'.center('x')
    SOURCE
    "int plus str" => [<<~'SOURCE', "+"],
      1 + 'a'
    SOURCE
    "str plus int" => [<<~'SOURCE', "+"],
      'a' + 1
    SOURCE
    "struct typo" => [<<~'SOURCE', "`z`"],
      Shop::Point.new(1,2).z
    SOURCE
    "data typo" => [<<~'SOURCE', "lon"],
      Shop::Coord.new(lat: 1, lng: 2).lon
    SOURCE
    "block var typo" => [<<~'SOURCE', "lable"],
      [Shop::Item.new("a")].each { |i| i.lable }
    SOURCE
    "private call" => [<<~'SOURCE', "sec"],
      class Pv
        private def sec = 1
      end
      Pv.new.sec
    SOURCE
    "exc typo" => [<<~'SOURCE', "mesage"],
      begin
      rescue KeyError => e
        e.mesage
      end
    SOURCE
    "module typo" => [<<~'SOURCE', "`g`"],
      module Mt
        def self.f = 1
      end
      Mt.g
    SOURCE
    "math typo" => [<<~'SOURCE', "sqrtt"],
      Math.sqrtt(1)
    SOURCE
    "File typo" => [<<~'SOURCE', "raed"],
      File.raed('x')
    SOURCE
  }.each do |description, (source, named)|
    it "reports #{description}" do
      expect(messages(source)).to contain_exactly(include(named))
    end
  end

  describe "a value that may be nil" do
    source = "found = Shop::Cart.new.find_item('a')\nfound.label\n"

    it "is only mentioned to whoever asked" do
      expect(messages(source)).to eq([])
      expect(messages(source, severities: { "possible-nil" => "hint" })).to contain_exactly(include("may be nil"))
    end

    it "is not nil once it has been looked at" do
      guarded = "found = Shop::Cart.new.find_item('a')\nfound&.label\nputs found.label if found\nreturn unless found\n\nfound.label\n"

      expect(messages(guarded, severities: { "possible-nil" => "hint" })).to eq([])
    end
  end
end
