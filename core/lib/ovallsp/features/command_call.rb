# frozen_string_literal: true

require "prism"
require_relative "syntax_path"

module Ovallsp
  module Features
    # The call whose arguments a place is among, written without
    # parentheses: `link_to "Home", |`.
    module CommandCall
      BODIES = [Prism::BlockNode, Prism::LambdaNode, Prism::DefNode, Prism::ParametersNode].freeze
      NAME = /\A[[:alpha:]_]\w*[?!]?\z/

      module_function

      # The byte range of the call's name, or nil.
      def name_at(root, source, offset)
        # What is being written after the last comma is no node yet.
        last = source.byteslice(0, offset).to_s.sub(/[ \t]*,?[ \t]*\z/, "").bytesize
        nodes = SyntaxPath.new(root, last).nodes.reverse
        call = nodes.take_while { |node| BODIES.none? { |type| node.is_a?(type) } }.find { |node| command?(node, last) } or return nil

        call.message_loc.start_offset...call.message_loc.end_offset
      end

      def command?(node, offset)
        node.is_a?(Prism::CallNode) && node.opening_loc.nil? && node.message_loc && node.message.match?(NAME) &&
          !node.arguments.nil? && node.message_loc.end_offset < offset && offset <= node.arguments.location.end_offset
      end
    end
  end
end
