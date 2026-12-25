# frozen_string_literal: true

module Ovallsp
  module Library
    # A gem the workspace depends on, and the directory its code is in.
    InstalledGem = Data.define(:name, :version, :path) do
      # A gem used from a checkout changes in place. An installed one is
      # written once, in a directory named for its version.
      def installed? = File.basename(path).start_with?("#{name}-#{version}")
    end

    # The gems a workspace's lockfile names, found on disk.
    #
    # The lockfile is read as text and the directories are looked for;
    # nothing here loads the Gemfile, which is a program and may only run in
    # a workspace the user trusts.
    class Bundle
      LOCKFILES = %w[Gemfile.lock gems.locked].freeze
      SECTION = /\A(?<kind>GEM|GIT|PATH|PLUGIN SOURCE)\s*\z/
      REMOTE = /\A  remote: (?<remote>.+)\z/
      REVISION = /\A  revision: (?<revision>\h+)/
      SPEC = /\A    (?<name>[^\s(]+) \((?<version>[^)]+)\)\s*\z/
      CONFIGURED_PATH = /^BUNDLE_PATH:\s*"?(?<path>[^"\n]+?)"?\s*$/

      # Bundler is the tool, not a dependency anybody calls into.
      IGNORED = %w[bundler].freeze

      Locked = Data.define(:name, :version, :kind, :remote, :revision)

      attr_reader :root

      def initialize(root:, gem_homes: Gem.path)
        @root = root
        @gem_homes = gem_homes
      end

      def lockfile
        @lockfile ||= LOCKFILES.map { |name| File.join(@root, name) }.find { |path| File.file?(path) }
      end

      # One entry for each locked gem that is installed. A gem locked for
      # several platforms is listed once for each, and is one gem.
      def gems
        @gems ||= locked.group_by(&:name).filter_map { |_, entries| entries.lazy.filter_map { |e| locate(e) }.first }
      end

      # The names of the locked gems that were not found. Nothing may be
      # said about what a class lacks while any is unread.
      def missing
        found = gems.map(&:name)
        (locked.map(&:name) - found - workspace_gems).uniq
      end

      def complete? = !lockfile.nil? && missing.empty?

      private

      def locked
        @locked ||= lockfile ? parse(File.read(lockfile, encoding: Encoding::UTF_8)) : []
      end

      def parse(text)
        section = nil
        text.each_line(chomp: true).with_object([]) do |line, found|
          if line.match?(/\A\S/)
            kind = SECTION.match(line)&.[](:kind)
            section = kind && { kind: kind }
          elsif section
            read_line(line, section, found)
          end
        end
      end

      def read_line(line, section, found)
        if (match = REMOTE.match(line)) then section[:remote] ||= match[:remote]
        elsif (match = REVISION.match(line)) then section[:revision] = match[:revision]
        elsif (match = SPEC.match(line)) && !IGNORED.include?(match[:name])
          found << Locked.new(name: match[:name], version: match[:version], kind: section[:kind],
                              remote: section[:remote], revision: section[:revision])
        end
      end

      def locate(entry)
        candidates = case entry.kind
                     when "PATH" then [path_gem(entry)]
                     when "GIT" then git_directories(entry)
                     else gem_directories.map { |dir| File.join(dir, "#{entry.name}-#{entry.version}") }
                     end
        path = candidates.compact.find { |candidate| File.directory?(candidate) }
        path && InstalledGem.new(name: entry.name, version: entry.version, path: path)
      end

      # A gem inside the workspace is read as part of the workspace.
      def path_gem(entry)
        path = File.expand_path(entry.remote.to_s, @root)
        path unless inside_workspace?(path)
      end

      def workspace_gems
        locked.select { |entry| entry.kind == "PATH" && path_gem(entry).nil? }.map(&:name)
      end

      def inside_workspace?(path)
        root = File.expand_path(@root)
        path == root || path.start_with?("#{root}/")
      end

      def git_directories(entry)
        repository = File.basename(entry.remote.to_s, ".git")
        directory = "#{repository}-#{entry.revision.to_s[0, 12]}"
        homes.flat_map do |home|
          checkout = File.join(home, "bundler", "gems", directory)
          # A repository of several gems keeps each in a directory of its own.
          [File.join(checkout, entry.name), checkout]
        end
      end

      def gem_directories = homes.map { |home| File.join(home, "gems") }

      def homes
        @homes ||= (configured_homes + @gem_homes).uniq
      end

      # Where `bundle install --path` or `bundle config path` put them.
      def configured_homes
        paths = [ENV["BUNDLE_PATH"], configured_path, "vendor/bundle"].compact.reject(&:empty?)
        paths.map { |path| File.expand_path(path, @root) }.uniq.flat_map do |path|
          Dir.glob(File.join(path, "ruby", "*")).sort.reverse + [path]
        end
      end

      def configured_path
        config = File.join(@root, ".bundle", "config")
        return nil unless File.file?(config)

        CONFIGURED_PATH.match(File.read(config, encoding: Encoding::UTF_8))&.[](:path)
      end
    end
  end
end
