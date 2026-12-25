# frozen_string_literal: true

require "etc"
require "rbconfig"
require_relative "../child_process"
require_relative "bundle"
require_relative "gem_reader"
require_relative "store"

module Ovallsp
  module Library
    # Brings a bundle's gems into the index: from the store where they are
    # already there, from worker processes where they are not.
    class Loader
      WORKER = File.expand_path("worker.rb", __dir__)
      MAX_WORKERS = 4

      def initialize(bundle:, store:, logger:)
        @bundle = bundle
        @store = store
        @logger = logger
      end

      # Yields each gem's summaries as they become available. True when
      # every gem of the bundle was read.
      def run(&)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        stored, unread = @bundle.gems.partition { |gem| deliver(gem, &) }
        delivered = stored.length + read_in_workers(unread, &)
        report(delivered, started)
        @store.prune
        @bundle.complete? && delivered == @bundle.gems.length
      end

      private

      def deliver(gem)
        summaries = @store.load(gem)
        return false unless summaries

        yield gem, summaries
        true
      end

      def read_in_workers(gems, &)
        return 0 if gems.empty?

        finished = Queue.new
        threads = shares(gems).map do |share|
          Thread.new do
            work_through(share, finished)
          ensure
            finished << :done
          end
        end
        collect(gems, finished, threads.length, &)
      ensure
        threads&.each { |thread| thread.kill.join }
      end

      def collect(gems, finished, running, &)
        by_name = gems.to_h { |gem| [gem.name, gem] }
        delivered = 0
        while running.positive?
          name = finished.pop
          next running -= 1 if name == :done

          delivered += 1 if by_name.key?(name) && deliver(by_name[name], &)
        end
        delivered
      end

      # Largest first onto the least loaded worker, so that they finish
      # together. Half the processors, because the editor is using them too.
      def shares(gems)
        count = [Etc.nprocessors / 2, MAX_WORKERS, gems.length].min.clamp(1, MAX_WORKERS)
        loads = Array.new(count) { [0, []] }
        gems.map { |gem| [GemReader.files(gem.path).sum { |file| File.size?(file) || 0 }, gem] }
            .sort_by { |size, gem| [-size, gem.name] }
            .each do |size, gem|
              least = loads.min_by(&:first)
              least[0] += size
              least[1] << gem
            end
        loads.map(&:last)
      end

      def work_through(gems, finished)
        command = [RbConfig.ruby, *$LOAD_PATH.flat_map { |path| ["-I", path.to_s] }, WORKER, @store.cache_root]
        ::IO.popen(command, "r+", err: ENV["OVALLSP_DEBUG_WORKER"] ? $stderr : File::NULL) do |worker|
          # Written from elsewhere, so that neither side waits for the other
          # with both pipes full.
          writer = Thread.new do
            gems.each { |gem| worker.puts([gem.name, gem.version, gem.path].join("\t")) }
            worker.close_write
          rescue Errno::EPIPE, IOError
            nil
          end
          completed = false
          worker.each_line(chomp: true) { |name| finished << name }
          completed = true
        ensure
          writer&.kill
          # The server is stopping; nobody is waiting for the rest.
          ChildProcess.signal(worker.pid, "TERM") unless completed
        end
      rescue SystemCallError => e
        @logger.error("could not read gems: #{e.class}: #{e.message}")
      end

      def report(delivered, started)
        seconds = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1)
        @logger.info("gems: read #{delivered} of #{@bundle.gems.length} in #{seconds}s")
        return if @bundle.missing.empty?

        @logger.warn("gems: not installed where they were looked for: #{@bundle.missing.first(10).join(", ")}")
      end
    end
  end
end
