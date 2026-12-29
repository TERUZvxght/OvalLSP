# frozen_string_literal: true

# A server built in process has this project's own directory for its
# workspace unless told otherwise, and would read this project's gems in the
# background of every example: slow, and a second publish nobody asked for.
# An example about gems says so with `installed_gems: true`.
RSpec.configure do |config|
  config.before do |example|
    next if example.metadata[:installed_gems]

    allow_any_instance_of(Ovallsp::Library::Session).to receive(:load).and_return(false)
  end
end
