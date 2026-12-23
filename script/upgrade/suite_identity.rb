# frozen_string_literal: true

# Loaded with `rspec --require` when Mastodon's own specs run with the engine
# installed. Records what booted, like spec/rails_helper.rb does for the
# engine's specs, so results can't be mistaken for those of another version
# or of a host without the engine.

require "fileutils"
require "json"
require_relative "../ci/revisions"

RSpec.configure do |config|
  config.before(:suite) do
    path = ENV.fetch("NEWSMAST_SPEC_IDENTITY_PATH")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.pretty_generate(
      "schema_version" => 1,
      "mode" => "upstream",
      "engine_loaded" => defined?(NewsmastMastodon::Engine) ? true : false,
      "gem_version" => (NewsmastMastodon::VERSION if defined?(NewsmastMastodon::VERSION)),
      "mastodon_version" => Mastodon::Version.to_s,
      "rails_version" => Rails.version,
      "ruby_version" => RUBY_VERSION,
      **Revisions.commits(gem: File.expand_path("../..", __dir__), host: Rails.root)
    ))
  end
end
