# frozen_string_literal: true

namespace :newsmast_mastodon do
  namespace :camfed do
    desc "Create the CAMA OAuth application and Pending role if they do not exist"
    task setup: :environment do
      app = Doorkeeper::Application.find_or_create_by!(name: "CAMA") do |record|
        record.redirect_uri = "urn:ietf:wg:oauth:2.0:oob"
        record.scopes = "read write follow push"
        record.confidential = false
      end
      app.update!(redirect_uri: "urn:ietf:wg:oauth:2.0:oob", scopes: "read write follow push", confidential: false)

      # Low position and no permissions: the role is only a visible profile badge.
      role = UserRole.create_with(position: 1, permissions: 0, highlighted: true)
                     .find_or_create_by!(name: NewsmastMastodon::Camfed::Config.pending_role_name)
      warn "WARNING: role #{role.name.inspect} has permissions; CAMA Pending members will receive them." if role.permissions.positive?

      puts "CAMA OAuth application id: #{app.id}"
      puts "Set CAMFED_OAUTH_APP_ID=#{app.id}"
      puts "CAMA Pending role: #{role.name.inspect} (id #{role.id}, position #{role.position})"
    end
  end
end
