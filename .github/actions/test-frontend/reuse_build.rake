# frozen_string_literal: true

# Mastodon's Rakefile, but `assets:precompile` keeps the frontend that is
# already in public/packs instead of running Vite. In the host:
#
#   bin/rake --rakefile reuse_build.rake assets:precompile
#
# The rest is Rails' own and runs as in a full build: the assets of the gems,
# and the static error page, which Mastodon renders with this gem's code loaded.
#
# A Rake task, not a script for `bin/rails runner`: with CI set, the runner
# loads all of the app, which needs a database, and there is none yet.

load File.expand_path("Rakefile", Dir.pwd)

Rake::Task["environment"].enhance do
  missing = [ Vite.config.manifest_path, Vite.config.manifest_assets_path ].reject { |path| Rails.root.join(path).file? }
  abort "::error::The reused frontend build has no #{missing.join(' and no ')}" if missing.any?

  Vite.config.build_command = "true"
end
