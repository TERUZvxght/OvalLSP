# frozen_string_literal: true

require "rbconfig"
require_relative "../index/symbol_id"
require_relative "../interpreter"

module Ovallsp
  module Diagnostics
    # Whether a constant can be found from where it is written, looking
    # where Ruby does: the namespaces around it, what the innermost of them
    # inherits, the top level, and for `A::B` what `A` is and inherits.
    class ConstantLookup
      # What a program asks for to find out which Ruby is running it.
      OTHER_RUBIES = %w[JRUBY_VERSION ENV_JAVA JRuby Truffle TruffleRuby].freeze

      def self.in(context)
        new(index: context.workspace_index, hierarchy: context.hierarchy_index, signatures: context.signatures,
            compiled: context.method_resolver.compiled_workspace)
      end

      # `compiled` is whether part of the workspace is written in C, where
      # constants are defined that no file here shows.
      def initialize(index:, hierarchy:, signatures:, compiled: false)
        @index = index
        @compiled = compiled
        @hierarchy = hierarchy
        @signatures = signatures
        @ancestors = {}
        # Classes that may inherit a constant from something unnamed.
        @unknown_ancestor = Set.new
      end

      # The full name of the constant `written` stands for, or nil.
      def resolve(written, nesting:)
        head, *rest = written.delete_prefix("::").split("::")
        scopes = scopes_of(written, nesting)
        scope = scopes.find { |candidate| declared?(candidate, head) }
        return nil unless scope || scopes.include?(nil) && declared?(nil, head)

        rest.reduce(path(scope, head)) do |name, inner|
          holder = [name, *ancestors(name)].find { |candidate| declared?(candidate, inner) } or return nil
          path(holder, inner)
        end
      end

      def found?(written, nesting:)
        head, *rest = written.delete_prefix("::").split("::")
        scopes = scopes_of(written, nesting)
        # RubyGems is in every program, whole, and in no gem or signature.
        return true if head == "Gem" || scopes.include?("Gem") || OTHER_RUBIES.include?(head)

        places = scopes.select { |scope| declared?(scope, head) }
        return standard_library?(head) || @unknown_ancestor.include?(scopes.first) if places.empty?

        rest.empty? || places.any? { |scope| path?(path(scope, head), rest) }
      end

      private

      def scopes_of(written, nesting) = written.start_with?("::") ? [nil] : scopes_from(nesting)

      def scopes_from(nesting)
        names = Array(nesting).map { |name| Index::SymbolId.bare_name(name.to_s) }
        enclosing = names.flat_map { |name| [name, *outer_of(name)] }
        enclosing + (names.first ? ancestors(names.first) + extended_with(names.first) : []) + [nil]
      end

      # In `class << self` a constant may be one of what the class extends,
      # or has had put in front of it there.
      def extended_with(name)
        @hierarchy.ancestors("::#{name}", singleton: true).select { |entry| entry.identified? && entry.origin == :extend }
                  .map { |entry| Index::SymbolId.bare_name(entry.name) }
      end

      # `class A::B` looks in `A::B` and not in `A`, but reporting on that
      # difference would tell people about lookup rules, not about typos.
      def outer_of(name)
        parts = name.split("::")
        (1...parts.length).map { |count| parts.first(count).join("::") }.reverse
      end

      def path?(name, rest)
        return true if rest.empty?

        head, *others = rest
        # What a constant that is a value has inside is not known here.
        return true unless class?(name)

        holder = [name, *ancestors(name)].find { |scope| declared?(scope, head) }
        holder ? path?(path(holder, head), others) : @compiled || @unknown_ancestor.include?(name)
      end

      # `Object`'s constants are the top level's, and are named that way.
      def path(scope, name) = scope && scope != "Object" ? "#{scope}::#{name}" : name

      def class?(name) = !@index.type_kind("::#{name}").nil? || !@signatures&.ancestors("::#{name}").to_a.empty?

      def declared?(scope, name)
        full = path(scope, name)
        owner = scope && "::#{scope}"
        !@index.type_kind("::#{full}").nil? || @index.constant_declaration_owners(name).include?(owner) ||
          @signatures&.constant?(full) || Interpreter.defines?(full)
      end

      def ancestors(name)
        @ancestors[name] ||= begin
          entries = @hierarchy.ancestors("::#{name}")
          names = entries.filter_map(&:name_or_nil).map { |entry| Index::SymbolId.bare_name(entry) }
          @unknown_ancestor << name unless entries.all?(&:identified?) && names.all? { |entry| class?(entry) }
          names.flat_map { |entry| [entry, *declared_ancestors(entry)] }.uniq - [name]
        end
      end

      def declared_ancestors(name)
        chain = @signatures&.ancestors("::#{name}") || []
        @unknown_ancestor << name if Signatures::Environment.unavailable?(chain)
        chain.map { |entry| Index::SymbolId.bare_name(entry) }
      end

      # `Bundler`, `IRB`, `ErrorHighlight`: part of every Ruby, whether or
      # not a lockfile names them.
      def standard_library?(name)
        names = self.class.standard_library
        names.nil? || names.include?(name.downcase)
      end

      def self.standard_library
        return @standard_library if defined?(@standard_library)

        @standard_library = Dir.children(RbConfig::CONFIG["rubylibdir"])
                               .to_set { |file| File.basename(file, ".rb").delete("_-").downcase }
      rescue SystemCallError
        @standard_library = nil
      end
    end
  end
end
