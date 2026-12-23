# frozen_string_literal: true

# Opens pages of a Mastodon host and lists the frontend files that they load:
#
#   bin/rails runner frontend_page.rb OUT
#
# Fails when a page doesn't answer, loads nothing that Vite built, or names a
# file that isn't there. frontend-reuse.yml compares the lists of two hosts.

require "action_dispatch/testing/integration"

# The web app, and a page without it.
pages = %w[/about /auth/sign_in]

session = ActionDispatch::Integration::Session.new(Rails.application)
session.host!(Rails.configuration.x.web_domain)
session.https!(Rails.configuration.x.use_https)

lists = pages.map do |page|
  status = session.get(page)
  abort "::error::#{page} answered #{status}" unless status == 200

  files = Nokogiri::HTML5(session.response.body).css("script[src], link[href]").filter_map { |tag| (tag["src"] || tag["href"])[%r{/packs[^?#]*}] }.uniq.sort
  abort "::error::#{page} loads nothing that Vite built" if files.none? { |file| file.end_with?(".js") } || files.none? { |file| file.end_with?(".css") }

  missing = files.reject { |file| Rails.public_path.join(file.delete_prefix("/")).file? }
  abort "::error::#{page} loads files that aren't there: #{missing.join(', ')}" if missing.any?

  [ page, *files ]
end

File.write(ARGV.fetch(0), "#{lists.flatten.join("\n")}\n")
puts "#{pages.join(' and ')} load #{lists.sum(&:size) - pages.size} files that are there"
