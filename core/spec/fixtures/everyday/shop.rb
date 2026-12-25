module Shop
  class Item
    attr_reader :name, :price
    attr_accessor :tags
    def initialize(name, price: 0)
      @name = name
      @price = price
      @tags = []
    end

    def label = "#{name}: #{price}"

    def cheaper_than?(other)
      price < other.price
    end

    def self.free(name)
      new(name, price: 0)
    end
  end

  class Cart
    include Enumerable
    LIMIT = 10
    NAMES = %w[a b].freeze
    def initialize
      @items = [Item.new("a")]
      @count = 0
    end

    def items
      @items
    end

    def first_item
      @items.first
    end

    def total
      return 0 if @items.empty?

      @items.sum(&:price)
    end

    def note
      @note ||= "memo"
    end

    def find_item(name)
      @items.find { |item| item.name == name }
    end

    def each(&block) = @items.each(&block)

    def add(item, qty = 1)
      @items << item
      self
    end
  end

  Point = Struct.new(:x, :y) do
    def dist = Math.sqrt(x * x + y * y)
  end
  Coord = Data.define(:lat, :lng)
end
