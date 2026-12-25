# frozen_string_literal: true

require "rbconfig"

module Ovallsp
  module Features
    # The file a string in the source names: what `require` loads and what
    # `render` shows.
    class SourceFiles
      OWN_LOAD_PATHS = %w[lib app/models app/controllers test spec . src].freeze

      def initialize(root:, gem_paths: [])
        @root = root
        @gem_paths = gem_paths
      end

      def required(feature, from: nil)
        return ruby_file(File.expand_path(feature, File.dirname(from))) if from

        load_paths.lazy.filter_map { |directory| ruby_file(File.join(directory, feature)) }.first
      end

      # `render "form"` in `app/views/posts/edit.html.erb` shows
      # `app/views/posts/_form.html.erb`.
      def rendered(name, directory:, partial:)
        folder, base = name.include?("/") ? [File.dirname(name.delete_prefix("/")), File.basename(name)] : [directory, name]
        return nil unless folder && @root

        views = File.join(@root, "app/views", folder)
        candidates = partial ? ["_#{base}"] : [base, "_#{base}"]
        candidates.lazy.filter_map { |file| template(views, file) }.first
      end

      private

      def template(views, file)
        return nil unless File.directory?(views)

        Dir.children(views).sort.find { |entry| entry.start_with?("#{file}.") }&.then { |entry| File.join(views, entry) }
      end

      def ruby_file(path)
        [path, "#{path}.rb"].find { |file| file.end_with?(".rb") && File.file?(file) }
      end

      def load_paths
        own = @root ? OWN_LOAD_PATHS.map { |directory| File.join(@root, directory) } : []
        own + @gem_paths.map { |path| File.join(path, "lib") } + [RbConfig::CONFIG["rubylibdir"]]
      end
    end
  end
end
