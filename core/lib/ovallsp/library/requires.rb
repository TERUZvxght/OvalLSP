# frozen_string_literal: true

require "rbconfig"
require_relative "bundle"

module Ovallsp
  module Library
    # The gems of a workspace with no lockfile: what its files `require`,
    # found where `gem install` puts it, and what that depends on. Answers
    # what `Bundle` answers.
    class Requires
      # `      s.add_runtime_dependency(%q<rack>.freeze, ["~> 3.0"])`
      DEPENDENCY = /^\s*s\.add_(?:runtime_)?dependency\(%q<(?<name>[^>]+)>/
      GEM_DIRECTORY = /\A(?<name>.+?)-(?<version>\d[^-]*)(?:-[^-].*)?\z/
      OWN_LOAD_PATHS = %w[. lib test spec app src].freeze

      attr_reader :root, :missing

      def initialize(root:, requires:, gem_homes: Gem.path)
        @root = root
        @homes = gem_homes.select { |home| File.directory?(home) }
        @missing = []
        @requires = requires
      end

      def gems
        @gems ||= with_dependencies(@requires.uniq.sort.filter_map { |feature| gem_of(feature) }.uniq)
      end

      def complete? = gems && missing.empty?

      private

      # nil for what is part of Ruby or of the workspace.
      def gem_of(feature)
        file = feature.delete_suffix(".rb").delete_suffix(".so")
        return nil if standard?(file) || own?(file)

        found = installed.values.find { |gem| provides?(gem, file) }
        @missing << feature unless found
        found
      end

      def standard?(file)
        [RbConfig::CONFIG["rubylibdir"], RbConfig::CONFIG["rubyarchdir"]].any? { |directory| code?(directory, file) } ||
          %w[rubygems thread enumerator fiber ruby2_keywords].include?(file)
      end

      def own?(file)
        File.absolute_path?(file) || OWN_LOAD_PATHS.any? { |directory| code?(File.join(@root, directory), file) }
      end

      def provides?(gem, file) = code?(File.join(gem.path, "lib"), file)

      def code?(directory, file)
        File.file?(File.join(directory, "#{file}.rb")) ||
          File.file?(File.join(directory, "#{file}.#{RbConfig::CONFIG["DLEXT"]}"))
      end

      # The newest of each, which is the one `require` activates.
      def installed
        @installed ||= @homes.flat_map { |home| Dir.glob(File.join(home, "gems", "*")) }
                             .filter_map { |path| named(path) }
                             .group_by(&:name).transform_values { |versions| versions.max_by { |gem| version(gem) } }
      end

      def named(path)
        match = GEM_DIRECTORY.match(File.basename(path))
        return nil unless match && Gem::Version.correct?(match[:version])

        InstalledGem.new(name: match[:name], version: match[:version], path: path)
      end

      def version(gem) = Gem::Version.new(gem.version)

      def with_dependencies(gems)
        found = gems.to_h { |gem| [gem.name, gem] }
        waiting = gems.dup
        while (gem = waiting.shift)
          dependencies(gem).each do |name|
            next if found.key?(name)

            dependency = installed[name]
            # One of Ruby's own, as a gem it also is.
            next @missing << name unless dependency || standard?(name.tr("-", "/"))

            waiting << (found[name] = dependency) if dependency
          end
        end
        found.values
      end

      # Read as text: a specification is a program.
      def dependencies(gem)
        directory = File.expand_path("../../specifications", gem.path)
        file = File.join(directory, "#{File.basename(gem.path)}.gemspec")
        file = File.join(directory, "default", File.basename(file)) unless File.file?(file)
        return [] unless File.file?(file)

        File.read(file, encoding: Encoding::UTF_8).scan(DEPENDENCY).flatten.uniq
      end
    end
  end
end
