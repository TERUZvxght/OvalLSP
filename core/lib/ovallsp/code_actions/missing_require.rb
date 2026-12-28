# frozen_string_literal: true

module Ovallsp
  module CodeActions
    # The `require` that a constant of Ruby's standard library needs.
    module MissingRequire
      FEATURES = {
        "Benchmark" => "benchmark", "CGI" => "cgi", "Coverage" => "coverage", "Date" => "date", "DateTime" => "date",
        "Delegator" => "delegate", "Digest" => "digest", "ERB" => "erb", "Etc" => "etc",
        "Fiddle" => "fiddle", "FileUtils" => "fileutils", "Find" => "find", "Forwardable" => "forwardable",
        "IPAddr" => "ipaddr", "JSON" => "json", "Logger" => "logger",
        "Net::HTTP" => "net/http", "Net::HTTPError" => "net/http", "Open3" => "open3",
        "OpenSSL" => "openssl", "OpenStruct" => "ostruct", "OptionParser" => "optparse", "PStore" => "pstore",
        "PTY" => "pty", "Pathname" => "pathname", "Psych" => "psych", "Reline" => "reline", "Resolv" => "resolv",
        "Ripper" => "ripper", "SecureRandom" => "securerandom", "Shellwords" => "shellwords",
        "SimpleDelegator" => "delegate", "Singleton" => "singleton", "Socket" => "socket", "StringIO" => "stringio",
        "StringScanner" => "strscan", "TCPServer" => "socket", "TCPSocket" => "socket", "TSort" => "tsort",
        "Tempfile" => "tempfile", "Timeout" => "timeout", "UDPSocket" => "socket", "UNIXSocket" => "socket",
        "URI" => "uri", "WeakRef" => "weakref", "YAML" => "yaml", "Zlib" => "zlib"
      }.freeze

      # What newer Rubies ship as gems: a project with a lockfile has them
      # only when the lockfile says so. By the gem's name, which is also the
      # feature's.
      GEMS = {
        "Base64" => "base64", "BigDecimal" => "bigdecimal", "CSV" => "csv", "Matrix" => "matrix",
        "Observable" => "observer", "Prime" => "prime", "Vector" => "matrix"
      }.freeze

      # What a Ruby has without asking, from that version on.
      BUILT_IN = { "Pathname" => 4 }.freeze

      module_function

      # `Net::HTTP::Get` needs what `Net::HTTP` does. The block answers
      # whether the project may load a gem of a name.
      def feature(written, ruby: RUBY_VERSION)
        segments = written.delete_prefix("::").split("::")
        known = segments.length.downto(1).map { |count| segments.first(count).join("::") }
        return if known.any? { |name| BUILT_IN.key?(name) && ruby.to_i >= BUILT_IN[name] }

        found = known.filter_map { |name| FEATURES[name] }.first and return found

        known.filter_map { |name| GEMS[name] }.find { |gem| yield gem }
      end
    end
  end
end
