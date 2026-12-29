# frozen_string_literal: true

require_relative "../../support/cursor_requests"

# A typo on what an instance variable or a partial's local holds: reported
# where the type is certain, in a class and in a template alike.
RSpec.describe "a report about what a template is given", :cursor do
  before do
    open_file(server, "file:///app/app/models/post.rb", "class Post\n  def title = 't'\nend\nclass Note\n  def titel = 1\nend\n")
    controller("articles", "@article = Post.new\n    @articles = [Post.new]")
  end

  def controller(name, body)
    open_file(server, "file:///app/app/controllers/#{name}_controller.rb",
              "class #{name.capitalize}Controller\n  def show\n    #{body}\n  end\nend\n")
  end

  def view(path, text) = open_file(server, "file:///app/app/views/#{path}.html.erb", text)

  def reported_in(path, text)
    view(path, text)
    reported("file:///app/app/views/#{path}.html.erb")
  end

  it "reports one on an instance variable of a class" do
    source = "class Widget\n  def show = @post = Post.new\n  def other = @post.titel\n  def unknown = @nothing.titel\nend\n"
    open_file(server, "file:///widget.rb", source)

    expect(reported("file:///widget.rb")).to eq(["Post has no method named `titel`"])
  end

  it "reports one on what the action assigned, and on what is drawn from it" do
    text = "<%= @article.titel %><% @articles.each do |post| %><%= post.title %><%= post.tilte %><% end %>"

    expect(reported_in("articles/show", text))
      .to eq(["Post has no method named `titel`", "Post has no method named `tilte`"])
  end

  it "says nothing where another controller draws the view too" do
    controller("notes", "@article = Note.new\n    render 'articles/show'")

    expect(reported_in("articles/show", "<%= @article.titel %><%= @other %>")).to be_empty
  end

  it "says nothing where a variable is set by a name nobody can read" do
    controller("articles", "@article = Post.new\n    instance_variable_set(name, 1)")

    expect(reported_in("articles/show", "<%= @article.titel %>")).to be_empty
  end

  it "reports one on a local every rendering gives a known type" do
    view("articles/show", "<%= render 'line', post: Post.new %>")

    expect(reported_in("articles/_line", "<%= post.titel %>")).to eq(["Post has no method named `titel`"])
  end

  it "says nothing about a local some rendering gives something unknown, or none" do
    view("articles/show", "<%= render 'line', post: Post.new %><%= render 'line', post: anything %>")
    view("articles/edit", "<%= render 'row', post: Post.new %><%= render 'row' %>")

    expect(reported_in("articles/_line", "<%= post.titel %>")).to be_empty
    expect(reported_in("articles/_row", "<%= post.titel %>")).to be_empty
  end

  # Whatever answers `to_partial_path` may be drawn by it: a decorator.
  it "says nothing about a local known only by the partial's name" do
    expect(reported_in("posts/_post", "<%= post.titel %>")).to be_empty
  end
end
