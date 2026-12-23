# frozen_string_literal: true

# Lets the two test servers find each other (script/federation/servers.sh loads
# it through RUBYOPT). Mastodon looks names up with Resolv::Hosts, so this only
# gives it another file than /etc/hosts, which would need an administrator.
require "resolv"

if ENV["FEDERATION_HOSTS"]
  Resolv::Hosts.send(:remove_const, :DefaultFileName)
  Resolv::Hosts.const_set(:DefaultFileName, ENV["FEDERATION_HOSTS"])
end
