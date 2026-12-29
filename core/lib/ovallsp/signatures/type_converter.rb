# frozen_string_literal: true

require "rbs"
require_relative "../index/symbol_id"
require_relative "../types"

module Ovallsp
  module Signatures
    # Converts `rbs` gem AST type objects into Ovallsp::Types values. RBS AST
    # objects are never stored anywhere long-lived themselves (Environment
    # converts on the way out of every query) — this is the one place that
    # translation happens (docs/design/tasks/012-rbs-rbi-and-external-signatures.md
    # "RBS AST objectを長寿命のWorkspaceIndexへ直接保存しない").
    #
    # Ovallsp::Types::Generic only models a single type argument
    # (docs/design/tasks/011-generic-types-and-block-inference.md), so a
    # two-argument container like `Hash[K, V]` necessarily loses its key
    # type here and keeps only the value type — the same simplification
    # Task 011's own generic model already accepts project-wide.
    module TypeConverter
      SELF = Types::TypeParameter.new(name: "self")
      INSTANCE = Types::TypeParameter.new(name: "instance")
      CLASS_OF_SELF = Types::TypeParameter.new(name: "class")

      module_function

      def convert(rbs_type)
        case rbs_type
        when RBS::Types::ClassInstance, RBS::Types::Interface
          convert_class_type(rbs_type)
        when RBS::Types::ClassSingleton
          Types.class_object(Types.core(simple_name(rbs_type.name)))
        when RBS::Types::Alias
          Types::Nominal.new(name: simple_name(rbs_type.name))
        when RBS::Types::Union
          Types.normalize_union(rbs_type.types.map { |t| convert(t) })
        when RBS::Types::Optional
          Types.normalize_union([convert(rbs_type.type), Types::NIL])
        when RBS::Types::Variable
          Types::TypeParameter.new(name: rbs_type.name.to_s)
        when RBS::Types::Proc
          convert_function(rbs_type.type)
        when RBS::Types::Tuple
          elements = rbs_type.types.map { |t| convert(t) }
          Types.array_of(Types.normalize_union(elements), elements: elements)
        when RBS::Types::Record
          convert_record(rbs_type)
        when RBS::Types::Literal
          boolean = [true, false].include?(rbs_type.literal)
          boolean ? Types::Nominal.new(name: "Boolean") : Types.core(rbs_type.literal.class.name).with(literal: rbs_type.literal)
        # Placeholders for the receiver, bound where a receiver is known.
        # A reader with no receiver substitutes nothing and gets UNKNOWN.
        when RBS::Types::Bases::Self then SELF
        when RBS::Types::Bases::Instance then INSTANCE
        when RBS::Types::Bases::Class then CLASS_OF_SELF
        when RBS::Types::Bases::Bottom then Types::NEVER
        when RBS::Types::Bases::Nil then Types::NIL
        when RBS::Types::Bases::Bool then Types::Nominal.new(name: "Boolean")
        else
          Types::UNKNOWN
        end
      rescue StandardError
        Types::UNKNOWN
      end

      def convert_class_type(rbs_type)
        name = simple_name(rbs_type.name)
        args = rbs_type.respond_to?(:args) ? rbs_type.args : []
        return Types.core(name) if args.empty?

        Types::Generic.new(name: name, type_args: args.map { |arg| convert(arg) }, rooted: true)
      end

      def convert_record(rbs_type)
        fields = rbs_type.all_fields.to_h do |name, (type, required)|
          converted = convert(type)
          [name, required ? converted : Types.normalize_union([converted, Types::NIL])]
        end
        Types.hash_of(Types.core("Symbol"), Types.normalize_union(fields.values), elements: fields)
      end

      # Shared by `RBS::Types::Proc` (a `^(...) -> ...` type expression) and
      # `RBS::Types::Block` (a method's `{ ... }` parameter) -- both wrap an
      # `RBS::Types::Function` the same way.
      def convert_function(fn)
        Types::ProcType.new(parameters: positional_parameter_types(fn), return_type: convert(fn.return_type))
      end

      # RBS models `(?)` -- "takes anything" -- as `UntypedFunction`, which
      # carries a return type and *no* parameter lists at all. Asking it for
      # `required_positionals` raises, and the blanket rescue around
      # signature building turned that into "this method has no signature",
      # which the unknown-method check reads as "RBS does not declare it".
      # `send`, `__send__`, `public_send`, `instance_exec` and `Proc#call`
      # are all declared that way, so ordinary Ruby was reported as a
      # mistake on every closed receiver (0.1.12).
      #
      # No parameters is the honest answer for such a function: nothing is
      # declared about them, and an empty list is what every caller here
      # already means by "nothing known".
      def positional_parameter_types(fn)
        return [] unless fn.respond_to?(:required_positionals)

        (fn.required_positionals + fn.optional_positionals + fn.trailing_positionals).map { |p| convert(p.type) }
      end

      # RBS type names are fully-qualified with a leading `::`. This
      # strips that prefix and keeps the path: `::Foo::Bar` -> "Foo::Bar",
      # `::Array` -> "Array".
      #
      # It used to take the last path component instead, which threw the
      # namespace away and made every nested type answer under a bare
      # name. Measured against the loaded RBS environment: **240 of 334
      # types are nested**, and of their 238 distinct basenames **27 are
      # also defined as classes in the installed gem corpus** -- `Error`,
      # `Node`, `Generator`, `Buffer`, `Location` and the like. Where a
      # workspace defines one, it shadowed the core type: `File.stat(x)`
      # answered as a workspace `Stat`, listing its methods and denying
      # the real ones. That is the ordinary path, not the rare one 0.4
      # permits shipping as a known limitation.
      #
      # `Signatures::Environment#rbs_type_name` already parses a
      # `::`-qualified string, and resolution prefers an exact qualified
      # match before falling back to a last-segment one, so this adds
      # information rather than removing an answer.
      #
      # What changes for a reader: an aliased core type now shows its real
      # path -- `Mutex.new` says `Thread::Mutex`, which is what it is.
      def simple_name(type_name)
        Ovallsp::Index::SymbolId.bare_name(type_name.to_s)
      end
    end
  end
end
