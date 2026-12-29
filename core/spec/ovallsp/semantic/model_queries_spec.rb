# frozen_string_literal: true

# `Post.where`, which Active Record writes and documents on a relation, and
# a scope that a concern gives whichever model includes it.
RSpec.describe "a model's queries" do
  let(:registry) { Ovallsp::Models::ModelRegistry.new }
  let(:workspace) { Ovallsp::WorkspaceIndex.new }
  let(:stack) { build_analysis_stack(workspace_index: workspace, model_registry: registry) }
  let(:service) do
    Ovallsp::Semantic::QueryService.new(
      local_inferencer: stack.local_inferencer, method_resolver: stack.method_resolver,
      model_registry: registry, signatures: AnalysisStackHelper.shared_signatures, workspace_index: workspace
    )
  end

  def document(path, text)
    Ovallsp::TextDocument.new(uri: "file://#{path}", text: text, version: 1, language_id: "ruby")
  end

  def index(path, text, source: :disk)
    stack.replace_file(Ovallsp::ParserService.new.summarize(document(path, text)).with(source: source))
  end

  before do
    registry.replace("Post" => { columns: [], associations: [] })
    index("/gems/ar-1.0/lib/relation.rb", <<~RUBY, source: :library)
      module ActiveRecord
        class Relation
          def where(*conditions) = self
        end
      end
    RUBY
    index("/app/live.rb", <<~RUBY)
      module Live
        extend ActiveSupport::Concern
        included do
          scope :alive, -> { where(id: 1) }
          enum :kind, %i[big small]
        end
      end
    RUBY
    index("/app/post.rb", "class Post < ApplicationRecord\n  include Live\nend\n")
  end

  let(:post) { Ovallsp::Types.class_object(Ovallsp::Types.core("Post")) }

  def type_of(source)
    text = document("/main.rb", source)
    service.type_at(text, text.char_offset_to_position(source.length)).to_s
  end

  it "are documented where a relation defines them" do
    expect(service.signatures_of(post, "where").map { |signature| signature[:label] }).to eq(["where(*conditions)"])
    expect(service.definitions_of(post, "where").map { |place| place[:uri] }).to eq(["file:///gems/ar-1.0/lib/relation.rb"])
  end

  it "are the project's own where it defines one of the name" do
    index("/app/post.rb", "class Post < ApplicationRecord\n  def self.where(only) = super\nend\n")

    expect(service.signatures_of(post, "where").map { |signature| signature[:label] }).to eq(["where(only)"])
  end

  it "include what a concern declares in its included block, as queries of the model" do
    expect(type_of("Post.alive")).to eq("Relation[Post]")
    expect(type_of("Post.not_big")).to eq("Relation[Post]")
    expect(service.members_of(post, prefix: "aliv").map(&:name)).to eq(["alive"])
    expect(service.members_of(Ovallsp::Types.class_object(Ovallsp::Types.core("Live")), prefix: "aliv")).to be_empty
  end
end
