# frozen_string_literal: true

require_relative "bundle"
require_relative "gem_reader"
require_relative "loader"
require_relative "requires"
require_relative "store"

module Ovallsp
  module Library
    # The gems of the workspace being edited, kept in its index. They are
    # read in the background and arrive a gem at a time; until the last one
    # has, nothing may be said about what a class that reaches into them
    # lacks, so `settled?` is asked before anything is.
    class Session
      # Where the project's Ruby keeps its gems, which is not always the Ruby
      # running this.
      attr_writer :gem_homes

      def initialize(analysis:, mutex:, logger:, cache_root:, gem_homes: Gem.path)
        @gem_homes = gem_homes
        @analysis = analysis
        @mutex = mutex
        @logger = logger
        @cache_root = cache_root
        @summaries = {}
        @run = 0
      end

      # Whether `root` says which gems it uses, or that has to be gathered
      # from what its files require.
      def self.locked?(root) = !Bundle.new(root: root).lockfile.nil?

      # Reads the bundle at `root`, or without one the gems that provide
      # `requires`. A later call supersedes one still going. Answers whether
      # anything about the index is different for it.
      def load(root, requires: nil)
        run = @mutex.synchronize { @run += 1 }
        bundle = bundle_of(root, requires)
        @gems = bundle.gems
        @root = root
        resolver = @analysis.method_resolver
        resolver.compiled_workspace = !root.nil? && GemReader.native?(root)
        return settle(bundle) if @loaded == bundle.gems

        @mutex.synchronize { resolver.library_state = :loading }
        seen = Set.new
        whole = loader(bundle).run { |_gem, summaries| install(summaries, run, seen) }
        @mutex.synchronize do
          next false unless @run == run

          (@summaries.keys - seen.to_a).each { |uri| remove(uri) }
          @analysis.method_summary_store.clear
          resolver.library_state = whole ? :complete : :partial
          # What is used from a checkout changes under the same version.
          @loaded = whole && bundle.gems.all?(&:installed?) ? bundle.gems : nil
          true
        end
      end

      # A gem's file somebody opened and closed goes back to being what was
      # read from the gem. False for a file that is not one.
      def restore(uri)
        summary = @summaries[uri] or return false

        add(summary)
        true
      end

      def include?(uri) = @summaries.key?(uri)

      # Bundler lets a project load only what its lockfile names.
      def may_require?(root, name) = !self.class.locked?(root) || Array(@gems).any? { |gem| gem.name == name }

      def gem_paths = Array(@gems).map(&:path)

      # Where the gems' signatures are: with the gem, or in the project's
      # collection, which is what the project chose where there are both. What
      # RBS describes itself is left to it: twice is an error to RBS.
      def signature_paths(described)
        own = Array(@gems).to_h { |gem| [gem.name, File.join(gem.path, "sig")] }.select { |_, path| File.directory?(path) }
        own.merge(@root ? SignatureCollection.directories(@root) : {}).except(*described).values.sort
      end

      private

      def bundle_of(root, requires)
        return Bundle.new(root: root, gem_homes: @gem_homes) unless requires

        Requires.new(root: root, requires: requires, gem_homes: @gem_homes)
      end

      # The gems are the ones already here.
      def settle(bundle)
        @mutex.synchronize do
          state = bundle.complete? ? :complete : :partial
          changed = @analysis.method_resolver.library_state != state
          @analysis.method_resolver.library_state = state
          changed
        end
      end

      def loader(bundle)
        Loader.new(bundle: bundle, store: Store.new(cache_root: @cache_root), logger: @logger)
      end

      def install(summaries, run, seen)
        @mutex.synchronize do
          next unless @run == run

          summaries.each do |summary|
            seen << summary.uri
            @summaries[summary.uri] = summary
            add(summary)
          end
        end
      end

      def add(summary)
        return unless @analysis.workspace_index.replace_file(summary)

        @analysis.hierarchy_index.replace_file(summary)
        @analysis.generated_method_index.replace_file(uri: summary.uri, facts: summary.generated_method_facts)
      end

      def remove(uri)
        @summaries.delete(uri)
        @analysis.remove_file(uri)
      end
    end
  end
end
