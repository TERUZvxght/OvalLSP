# frozen_string_literal: true

require "digest"
require "fileutils"
require_relative "../cache/key"
require_relative "../cache/store"
require_relative "../index/file_summary"

module Ovallsp
  module Library
    # What each gem declares, kept on disk between sessions and shared by
    # every workspace: an installed gem of one version does not change.
    class Store
      # Cache::Store sweeps the workspaces beside this directory, and skips it.
      DIRECTORY = Cache::Store::GEMS_DIRECTORY
      A_DAY = 24 * 60 * 60
      UNUSED_FOR = 60 * A_DAY

      attr_reader :cache_root

      def initialize(cache_root:)
        @cache_root = cache_root
        @paths = {}
        @root = File.join(cache_root, DIRECTORY)
        @directory = File.join(@root, self.class.generation)
      end

      # Summaries written by another version of this server, or of the
      # parser, are not read.
      def self.generation
        Digest::SHA256.hexdigest(
          ["schema=#{Cache::Key::SCHEMA_VERSION}", "ovallsp=#{Ovallsp::VERSION}", "prism=#{Prism::VERSION}",
           "ruby=#{RUBY_VERSION}"].join("|")
        )[0, 16]
      end

      def path_for(gem)
        @paths[gem] ||= begin
          state = gem.installed? ? nil : changed_at(gem)
          File.join(@directory, "#{Digest::SHA256.hexdigest("#{gem.path}|#{gem.version}|#{state}")}.gem")
        end
      end

      def include?(gem) = File.file?(path_for(gem))

      # nil when the gem has not been read, or what was written cannot be.
      def load(gem)
        path = path_for(gem)
        return nil unless File.file?(path)

        summaries = Marshal.load(File.binread(path)) # rubocop:disable Security/MarshalLoad
        return nil unless summaries.is_a?(Array) && summaries.all?(Index::FileSummary)

        FileUtils.touch(path) if Cache::Store.seconds_since_write(path) > A_DAY
        summaries
      rescue StandardError
        nil
      end

      def save(gem, summaries)
        FileUtils.mkdir_p(@directory, mode: 0o700)
        path = path_for(gem)
        temporary = "#{path}.#{Process.pid}.tmp"
        File.binwrite(temporary, Marshal.dump(summaries), perm: 0o600)
        File.rename(temporary, path)
      end

      # Other versions' directories, and gems nobody has opened for a while.
      def prune
        old = Cache::Store.children_of(@root).reject { |path| path == @directory }
        old += Cache::Store.children_of(@directory)
        old.each do |path|
          Cache::Store.remove_within(@root, path) if Cache::Store.seconds_since_write(path) > UNUSED_FOR
        end
      end

      private

      def changed_at(gem)
        GemReader::CODE_DIRECTORIES.flat_map { |directory| Dir.glob(File.join(gem.path, directory, "**", "*.rb")) }
                                   .then { |files| [files.length, files.map { |file| File.mtime(file).to_i }.max] }
                                   .join(":")
      end
    end
  end
end
