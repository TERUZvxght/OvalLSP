# frozen_string_literal: true

require_relative "../../support/cursor_requests"

RSpec.describe "what a partial is given", :cursor do
  POST_MODEL = "class Post < ApplicationRecord\n  scope :recent, -> { order(:id) }\n  def headline = 'x'\nend\n"

  before do
    open_file(server, "file:///app/app/models/post.rb", POST_MODEL)
  end

  def template(path, text) = open_file(server, "file:///app/app/views/#{path}.html.erb", text)

  def type_in(path, source)
    request(:hover_result, source, uri: "file:///app/app/views/#{path}.html.erb")&.dig(:contents, :value)
  end

  it "takes the locals of the call that renders it" do
    template("posts/index", "<%= render 'form', count: 1, post: Post.new %>")

    expect(type_in("posts/_form", "<% cou|>nt %>")).to include("Integer")
    expect(type_in("posts/_form", "<% pos|>t %>")).to include("Post")
  end

  it "names an element of a collection after the partial, or as the call says" do
    template("home/index", "<%= render partial: 'shared/row', collection: Post.recent, as: :item %>")
    template("home/all", "<%= render partial: 'shared/line', collection: [1, 2] %>")

    expect(type_in("shared/_row", "<% ite|>m %>")).to include("Post")
    expect(type_in("shared/_row", "<% item_counte|>r %>")).to include("Integer")
    expect(type_in("shared/_line", "<% lin|>e %>")).to include("Integer")
  end

  it "holds every type it is rendered with" do
    template("posts/index", "<%= render 'cell', value: 1 %><%= render 'cell', value: 'x' %>")

    expect(type_in("posts/_cell", "<% valu|>e %>")).to include("Integer", "String")
  end

  it "takes what a partial that renders it was given" do
    template("posts/index", "<%= render 'outer', count: 1 %>")
    template("posts/_outer", "<%= render 'inner', total: count %>")

    expect(type_in("posts/_inner", "<% tota|>l %>")).to include("Integer")
  end

  it "holds the record a partial is named after, whoever renders it" do
    expect(type_in("posts/_post", "<% pos|>t %>")).to include("Post")
    expect(type_in("posts/_other", "<% othe|>r %>")).to be_nil
  end

  it "takes the instance variables of what renders it" do
    open_file(server, "file:///app/app/controllers/posts_controller.rb",
              "class PostsController < ApplicationController\n  def index\n    @total = 1\n  end\nend\n")
    template("posts/index", "<%= render 'summary' %>")

    expect(type_in("posts/_summary", "<% @tota|>l %>")).to include("Integer")
  end

  it "reads the locals a template declares" do
    source = "<%# locals: (post:, compact: false) -%>\n<% compac|>t %>"

    expect(type_in("posts/_card", source)).to include("Boolean")
  end

  it "answers for a partial that renders itself" do
    source = "<% node|>s %><%= render 'tree', nodes: nodes %>"
    template("posts/index", "<%= render 'tree', nodes: [1] %>")

    expect(type_in("posts/_tree", source)).to include("Integer")
  end

  it "completes the names" do
    template("posts/index", "<%= render 'form', headcount: 1 %>")
    found = request(:completion_result, "<% headc|> %>", uri: "file:///app/app/views/posts/_form.html.erb")

    expect((found.is_a?(Hash) ? found[:items] : found).map { |item| item[:label] }).to include("headcount")
  end
end
