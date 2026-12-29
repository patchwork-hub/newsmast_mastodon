# frozen_string_literal: true

require "newsmast_mastodon/version"
require "newsmast_mastodon/railtie" if defined?(Rails::Railtie)
require "newsmast_mastodon/engine" if defined?(Rails::Engine)
require "newsmast_mastodon/migration_compatibility"
require "newsmast_mastodon/custom_relay_config"
require "newsmast_mastodon/video_timeline_config"
require "newsmast_mastodon/image_timeline_config"
require "newsmast_mastodon/brand_account_ownership_config"
require "newsmast_mastodon/installation_guard"
require "newsmast_mastodon/install_instructions"
require "newsmast_mastodon/install_manifest"
require "newsmast_mastodon/schema_load_migrations"
require "newsmast_mastodon/account_uri_deduplication"
require "newsmast_mastodon/materialized_view_ownership"

module NewsmastMastodon
  class Error < StandardError; end
end
