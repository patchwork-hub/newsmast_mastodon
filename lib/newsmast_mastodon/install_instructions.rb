# frozen_string_literal: true

module NewsmastMastodon
  # Text shown to operators who install the gem into a Mastodon host. The gem
  # is not published to RubyGems: hosts pin the signed release tag for the
  # running version (see docs/internal/mastodon-upgrade/release.md).
  module InstallInstructions
    REPOSITORY = "https://github.com/patchwork-hub/newsmast_mastodon.git"

    module_function

    def gemfile_pin(version = NewsmastMastodon::VERSION)
      %(gem "newsmast_mastodon", git: "#{REPOSITORY}", tag: "v#{version}")
    end
  end
end
