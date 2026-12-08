# frozen_string_literal: true

namespace :newsmast_mastodon do
  namespace :camfed do
    desc "Create the CAMA OAuth application if it does not exist"
    task setup: :environment do
      app = Doorkeeper::Application.find_or_create_by!(name: "CAMA") do |record|
        record.redirect_uri = "urn:ietf:wg:oauth:2.0:oob"
        record.scopes = "read write follow push"
        record.confidential = false
      end
      app.update!(redirect_uri: "urn:ietf:wg:oauth:2.0:oob", scopes: "read write follow push", confidential: false)

      puts "CAMA OAuth application id: #{app.id}"
      puts "Set CAMFED_OAUTH_APP_ID=#{app.id}"
    end
  end
end
