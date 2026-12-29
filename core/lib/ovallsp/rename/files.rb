# frozen_string_literal: true

require_relative "../models/naming"
require_relative "../uri_util"

module Ovallsp
  module Rename
    # The files whose names follow from a class's: under `app/`, Rails finds
    # `Shop::LineItem` in `shop/line_item.rb` and nowhere else. A file that
    # something requires is not found by its class's name and stays.
    module Files
      module_function

      # `[old uri, new uri]` for the file that is named after the class, and
      # the directory of what it holds. `uris` is where it is declared: its
      # own file, or, for a namespace that has none, the files inside it.
      def moves(uris, full_name, new_name)
        old, new = [full_name, [*full_name.split("::")[0...-1], new_name].join("::")]
                   .map { |name| Models::Naming.underscore(name).gsub("::", "/") }
        return [] if old == new

        uris.flat_map do |uri|
          root = UriUtil.to_path(uri).to_s[%r{\A.*/app/.*?(?=/#{Regexp.escape(old)}(?:/|\.rb\z))}] or next []
          [".rb", ""].map { |ending| ["#{root}/#{old}#{ending}", "#{root}/#{new}#{ending}"] }
        end.uniq.select { |from, _| File.exist?(from) }.map { |pair| pair.map { |place| UriUtil.from_path(place) } }
      end

      # Whether something is where one of them would go.
      def taken(moves) = moves.map(&:last).find { |uri| File.exist?(UriUtil.to_path(uri)) }
    end
  end
end
