# frozen_string_literal: true

# Does all of Mastodon's `assets:precompile` except Vite's build, which is
# already in public/packs. Run it in the host: bin/rails runner reuse_build.rb
#
# The rest is Rails' own: the assets of the gems, and the static error page,
# which Mastodon renders with this gem's code loaded.

missing = [ Vite.config.manifest_path, Vite.config.manifest_assets_path ].reject { |path| Rails.root.join(path).file? }
abort "::error::The reused frontend build has no #{missing.join(' and no ')}" if missing.any?

Vite.config.build_command = "true"
Rails.application.load_tasks
Rake::Task["assets:precompile"].invoke
