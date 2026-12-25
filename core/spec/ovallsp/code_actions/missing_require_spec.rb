# frozen_string_literal: true

require "open3"
require "rbconfig"
require_relative "../../unit_spec_helper"
require_relative "../../../lib/ovallsp/code_actions/missing_require"

RSpec.describe Ovallsp::CodeActions::MissingRequire do
  # Asked of Ruby: each constant is not there, and is once its feature is
  # required.
  it "names the feature that defines each constant" do
    program = <<~'RUBY'
      defined_now = ->(name) { name.split("::").inject(Object) { |scope, part| scope.const_get(part) } && true rescue false }
      ARGV.each_slice(2) do |name, feature|
        fork do
          before = defined_now.(name)
          require feature
          puts "#{name} #{before} #{defined_now.(name)}"
        end
      end
      Process.waitall
    RUBY
    output, = Open3.capture2e(TestEnvironment.clean_env, RbConfig.ruby, "-W0", "-e", program, *described_class::FEATURES.to_a.flatten)

    expect(output.lines(chomp: true)).to match_array(described_class::FEATURES.keys.map { |name| "#{name} false true" })
  end

  it "answers for what is inside one, and for a gem only where it may be loaded" do
    expect(described_class.feature("::Digest::SHA256")).to eq("digest")
    expect(described_class.feature("Other::JSON")).to be_nil
    expect(described_class.feature("CSV::Row") { |gem| gem == "csv" }).to eq("csv")
    expect(described_class.feature("CSV::Row") { false }).to be_nil
  end
end
