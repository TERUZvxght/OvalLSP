# frozen_string_literal: true

require "yaml"

module Ovallsp
  module Library
    # The signatures `rbs collection install` put beside a project, for the
    # gems that have none of their own.
    module SignatureCollection
      LOCKFILE = "rbs_collection.lock.yaml"

      module_function

      # The directory of each gem that has one, by the gem's name. A gem that
      # is locked and not installed there is one whose signatures come from
      # the gem or from RBS itself.
      def directories(root)
        lockfile = File.join(root, LOCKFILE)
        return {} unless File.file?(lockfile)

        written = YAML.safe_load(File.read(lockfile, encoding: Encoding::UTF_8))
        home = File.expand_path(written.fetch("path"), root)
        written.fetch("gems", []).to_h { |gem| [gem.fetch("name"), File.join(home, gem.fetch("name"), gem.fetch("version").to_s)] }
               .select { |_, directory| File.directory?(directory) }
      rescue SystemCallError, Psych::Exception, KeyError, NoMethodError, TypeError
        {}
      end
    end
  end
end
