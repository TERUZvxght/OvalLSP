# frozen_string_literal: true

# Classes built on a framework: what is written in the framework, what
# other gems add to it as it loads, and what only the running application
# knows.
RSpec.describe "classes built on a framework" do
  framework = <<~'RUBY'
    module ActiveSupport
      module Concern
        def included(base = nil, &block) = super
      end
      module Rescuable
        extend Concern
        module ClassMethods
          def rescue_from(*klasses, with: nil) = 1
        end
      end
    end
    module Other
      module Core
        def unrelated = 1
      end
    end
    module ActionController
      module Core
        extend ActiveSupport::Concern
        module ClassMethods
          def before_action(*names, **options, &block) = 1
          def helper_method(*names) = 1
        end
        def params = {}
        def render(*args) = 1
      end
      class Base
        include Core
        include ActiveSupport::Rescuable
      end
    end
  RUBY

  let(:registry) { Ovallsp::Runtime::AncestryRegistry.new }

  def summarize(path, text)
    document = Ovallsp::TextDocument.new(uri: "file://#{path}", text: text, version: 1, language_id: "ruby")
    [document, Ovallsp::ParserService.new.summarize(document)]
  end

  define_method(:messages) do |source, gem: ""|
    stack = build_analysis_stack
    stack.method_resolver.library_state = :complete
    [framework, gem].each_with_index do |text, at|
      stack.replace_file(summarize("/gems/part-#{at}.0/lib/part.rb", text).last.with(source: :library))
    end
    document, summary = summarize("/app.rb", source)
    stack.replace_file(summary)
    Ovallsp::Diagnostics::Engine.new.analyze(
      document: document,
      semantic_context: stack.semantic_context(route_registry: Ovallsp::Routes::RouteRegistry.new, ancestry_registry: registry)
    ).map(&:message)
  end

  controller = <<~'RUBY'
    class PostsController < ActionController::Base
      before_action :load
      helper_method :theme
      rescue_from ArgumentError, with: :load
      def theme = "x"
      def load = params
      def show
        render :show
        rendr :show
      end
    end
  RUBY

  it "reports a misspelt call beside the macros every controller has" do
    expect(messages(controller)).to eq(["PostsController has no method named `rendr`"])
  end

  it "says nothing where a macro nobody knows may define what is called" do
    expect(messages(controller.sub("helper_method :theme", "unheard_of :theme"))).to eq([])
  end

  it "says nothing where a validation adds the attribute that is called" do
    source = "class Form\n  def self.validates(*names, **options) = 1\n  validates :word, confirmation: true\n  def go = word_confirmation\nend\n"

    expect(messages(source)).to eq([])
    expect(messages(source.sub("confirmation: true", "presence: true"))).to eq(["Form has no method named `word_confirmation`"])
  end

  {
    "in a load hook" => "ActiveSupport.on_load(:action_controller) { include Extra::Helpers }",
    "in a railtie's load hook" => "module Extra\n  class Railtie\n    ActiveSupport.on_load(:action_controller) do\n      include Extra::Helpers\n    end\n  end\nend",
    "by naming the class" => "module Extra\n  def self.setup = ActionController::Base.include(Helpers)\nend",
    "through send" => "ActionController::Base.send(:include, Extra::Helpers)",
    "in a class_eval" => "module Extra\n  ActionController::Base.class_eval { include Extra::Helpers }\nend"
  }.each do |way, code|
    it "knows what a gem adds #{way}" do
      added = "module Extra\n  module Helpers\n    def rendr(name) = 1\n  end\nend\n#{code}\n"

      expect(messages(controller, gem: added)).to eq([])
    end
  end

  it "says nothing of a concern's `included` where Active Support is not there to read" do
    expect(messages("module Listed\n  extend NotInstalled::Concern\n  included do\n    1\n  end\nend\n"))
      .to eq(["cannot resolve constant `NotInstalled`"])
  end

  # What a gem defines from inside a method leaves its source saying less
  # than the application does.
  describe "with the application running" do
    defining = "module ActionController\n  class Base\n    %w[a b].each { |name| define_method(\"current_\#{name}\") { 1 } }\n  end\nend\n"

    def answer(names, instance: [], singleton: [], dynamic: false)
      classes = names.to_h do |name|
        surface = name.start_with?("surface:")
        [name, surface ? { instanceMethods: instance, singletonMethods: singleton, dynamicInstance: dynamic, dynamicSingleton: dynamic } : nil]
      end
      registry.install(object_ancestors: %w[Object Kernel BasicObject], classes: classes)
    end

    let(:known) { { instance: %w[render params current_a], singleton: %w[before_action helper_method rescue_from] } }

    before { registry.activate! }

    it "asks what the class inherits, and says nothing until it is told" do
      expect(messages(controller, gem: defining)).to eq([])
      answer(registry.drain_pending)
      expect(messages(controller, gem: defining)).to eq([])

      expect(registry.drain_pending).to eq(["surface:ActionController::Base"])
    end

    it "reports what neither the source nor the application has" do
      answer(["PostsController", "surface:ActionController::Base"], **known)

      expect(messages(controller, gem: defining)).to eq(["PostsController has no method named `rendr`"])
    end

    it "says nothing of a method only the application has" do
      answer(["PostsController", "surface:ActionController::Base"], **known, instance: %w[render params rendr])

      expect(messages(controller, gem: defining)).to eq([])
    end

    it "says nothing where the application answers names it does not list" do
      answer(["PostsController", "surface:ActionController::Base"], **known, dynamic: true)

      expect(messages(controller, gem: defining)).to eq([])
    end

    it "says nothing about what a module calls on whatever includes it" do
      answer(["Findable", "surface:Object"])

      expect(messages("module Findable\n  def find = params[:id]\nend\n", gem: defining)).to eq([])
    end
  end
end
