# frozen_string_literal: true

# Loaded with `rspec --require` when Mastodon's own specs run with the engine
# installed. Records what booted, like spec/rails_helper.rb does for the
# engine's specs, so results can't be mistaken for those of another version
# or of a host without the engine.

require "fileutils"
require "json"
require_relative "../ci/revisions"

# These upstream specs start with email enabled to test delivery or opting out.
# The gem's signup and settings specs separately verify the default-off policy.
email_opt_in_specs = %r{
  spec/(?:services/appeal_service|requests/api/v1/reports|
          system/disputes/appeals|system/settings/preferences/notifications)_spec\.rb\z
}x

# Mastodon's threading helper starts fresh threads without the strategy
# established in spec_helper. Give each worker its own scoped strategy.
module TagSpecSearchStrategy
  def multi_threaded_execution(thread_count)
    super(thread_count) do |index|
      Chewy.strategy(:urgent) { yield(index) }
    end
  end
end

RSpec.configure do |config|
  config.prepend TagSpecSearchStrategy, file_path: %r{spec/models/tag_spec\.rb\z} if ENV["ES_ENABLED"] == "true"

  # Opt in on hosts with ML-DSA support. Keep all upstream assertions and
  # every other skip intact. Unsupported providers will fail this run.
  if ENV["NEWSMAST_TEST_ML_DSA"] == "true"
    config.define_derived_metadata(file_path: %r{spec/lib/activitypub/object_integrity_proof_spec\.rb\z}) do |metadata|
      metadata.delete(:skip) if metadata[:skip] == "waiting for ubuntu-26.04 runners"
    end
  end

  config.around(:each, file_path: email_opt_in_specs) do |example|
    flag = "DEFAULT_EMAIL_NOTIFICATIONS_ENABLED"
    original = ENV[flag]
    ENV[flag] = "true"
    example.run
  ensure
    ENV[flag] = original
  end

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
