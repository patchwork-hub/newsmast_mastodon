# frozen_string_literal: true

# Prints the GitHub Release notes for a version: the Gemfile pin for its tag,
# followed by the version's CHANGELOG entry.
#
#   ruby script/release/release_notes.rb 4.7.7.0 [CHANGELOG.md]
#
# Exits non-zero when CHANGELOG has no dated entry for the version.

REPOSITORY = "https://github.com/patchwork-hub/newsmast_mastodon.git"

version = ARGV.fetch(0) { abort "usage: release_notes.rb VERSION [CHANGELOG]" }
changelog = File.read(ARGV.fetch(1, "CHANGELOG.md"), encoding: "UTF-8")

heading = /^## \[#{Regexp.escape(version)}\] - \d{4}-\d{2}-\d{2}\n/
start = changelog =~ heading or abort "CHANGELOG has no dated entry for #{version}"
body = changelog[(start + Regexp.last_match[0].length)..]
body = body[/\A.*?(?=^## \[|\z)/m].strip

mastodon = version.split(".").first(3).join(".")
puts <<~NOTES
  Targets Mastodon #{mastodon}. Pin it in the host Gemfile:

  ```ruby
  gem "newsmast_mastodon", git: "#{REPOSITORY}", tag: "v#{version}"
  ```

  #{body}
NOTES
