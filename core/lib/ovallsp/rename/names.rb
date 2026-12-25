# frozen_string_literal: true

require "prism"

module Ovallsp
  module Rename
    # Which names Ruby takes for which kind of thing.
    module Names
      LETTER = "[[:alpha:]_[^\\x00-\\x7F]]"
      SMALL = "[a-z_[^\\x00-\\x7F]]"
      WORD = "[[:alnum:]_[^\\x00-\\x7F]]*"
      LOCAL = /\A#{SMALL}#{WORD}\z/
      METHOD = /\A#{LETTER}#{WORD}[?!=]?\z/
      CONSTANT = /\A[[:upper:]]#{WORD}\z/
      IDENTIFIER_PATTERNS = {
        local_variable: LOCAL, keyword: LOCAL, instance_method: METHOD, singleton_method: METHOD,
        ivar: /\A@#{LETTER}#{WORD}\z/, cvar: /\A@@#{LETTER}#{WORD}\z/,
        class: CONSTANT, module: CONSTANT, constant: CONSTANT
      }.freeze
      READABLE = { instance_method: "method", singleton_method: "method", ivar: "instance variable", cvar: "class variable",
                   local_variable: "local variable", keyword: "keyword" }.freeze

      module_function

      # **The kinds a Ruby keyword breaks.** This was `:local_variable`
      # alone, so `end`, `if` and `class` were accepted as a *method's*
      # new name and the rewritten call sites did not parse.
      #
      # The definition survives -- `def end` is legal Ruby -- and the
      # receiverless call does not, which is exactly what a rename
      # produces, since it rewrites the declaration and every reference
      # including the bare ones:
      #
      #   $ ruby -e 'begin; eval(%q{class Z; def if; 1; end; def go; if; end; end}); puts "legal"; rescue SyntaxError; puts "SyntaxError"; end'
      #   # => SyntaxError
      #   # ruby 3.4.10
      #
      # Constants, classes and modules are absent deliberately rather
      # than forgotten: their patterns require a leading capital and
      # every Ruby keyword is lower case, so no keyword can reach them.
      # `@ivar` and `@@cvar` carry a sigil for the same reason.
      KEYWORD_WOULD_BREAK = %i[local_variable instance_method singleton_method].freeze

      def valid?(kind, name)
        pattern = IDENTIFIER_PATTERNS[kind]
        return true unless pattern
        return false unless pattern.match?(name.to_s)

        return true unless KEYWORD_WOULD_BREAK.include?(kind)
        return !reserved_word?(name.to_s) if kind == :local_variable

        usable_as_a_bare_call?(name.to_s)
      end

      # **A method's name and a local's are different grammars**, and one
      # question was asked for both. `#reserved_word?` below tests whether
      # the name can be *assigned to*, which `world!` and `world?` cannot
      # -- so the commonest naming convention in Ruby was refused as
      # though it were `end`. Found by the 2026-09-05 critical review, R08.
      #
      # The question a method rename actually asks is the one
      # `KEYWORD_WOULD_BREAK`'s own comment states: a rename rewrites the
      # definition *and* every reference, bare ones included, so the new
      # name has to work as a receiverless call.
      #
      #   $ ruby -rprism -e '
      #   %w[world world! world? nil self if end].each do |n|
      #     r = Prism.parse(n)
      #     node = r.success? ? r.value.statements&.body&.first : nil
      #     puts format("%-7s parse=%-5s node=%s", n, r.success?,
      #                 node ? node.class.name.split("::").last : "-")
      #   end
      #   '
      #   # => world   parse=true  node=CallNode
      #   #    world!  parse=true  node=CallNode
      #   #    world?  parse=true  node=CallNode
      #   #    nil     parse=true  node=NilNode
      #   #    self    parse=true  node=SelfNode
      #   #    if      parse=false node=-
      #   #    end     parse=false node=-
      #   # ruby 3.4.10, prism 1.9.0
      #
      # **Parsing is not enough**, which is the half a success check alone
      # would miss: `nil` and `self` parse and are not calls, so a method
      # renamed to either would break every call site while the file still
      # parsed. The node has to *be* a receiverless call of that name --
      # the structure, not just the absence of an error.
      #
      # `world=` fails this, and keeps failing it: a setter rename has to
      # answer for arity and call syntax too, which is its own decision
      # and not one this method should make by accident.
      def usable_as_a_bare_call?(name)
        result = Prism.parse(name)
        return false unless result.success?

        node = result.value.statements&.body
        return false unless node&.length == 1

        call = node.first
        call.is_a?(Prism::CallNode) && call.receiver.nil? && call.name.to_s == name
      end

      # **Every Ruby keyword matched the local pattern**, so `end`,
      # `class`, `nil` and `self` were all accepted and the applied file
      # did not parse:
      #
      #   $ ruby -e '
      #   %w[beta end class nil self].each do |name|
      #     begin
      #       eval("#{name} = 1")
      #       puts "legal"
      #     rescue SyntaxError
      #       puts "SyntaxError"
      #     end
      #   end
      #   '
      #   # => legal
      #   # => SyntaxError
      #   # => SyntaxError
      #   # => SyntaxError
      #   # => SyntaxError
      #   # ruby 3.4.10
      #
      # Asked of the parser rather than typed out as a list, so it
      # cannot go stale: a keyword is exactly a name no assignment can
      # bind. `name` has already matched the local pattern here, so it
      # is a bare lowercase word and nothing else.
      def reserved_word?(name)
        !Prism.parse("#{name} = nil").success?
      end
    end
  end
end
