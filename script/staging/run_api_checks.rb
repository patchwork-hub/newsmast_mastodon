# frozen_string_literal: true

# Sends the requests of the API collection to a Mastodon on this machine, with
# synthetic accounts, and checks the exact status, the answer and what is there
# afterwards (script/staging/api_checks.rb):
#
#   ruby script/staging/run_api_checks.rb --deployment deployment.json \
#     --revision revision.json --accounts accounts.json --out DIR
#
# The files are those of run_smoke_checks.rb, but deployment.json must be a
# rehearsal, and smoke_accounts.rb must have created the accounts with
# `live-api`. The settings in StagingSmoke::ApiChecks::SETTINGS must be the
# host's. A feature that the host has turned off is a failure, not a pass.
#
# Writes DIR/api.json and DIR/api.md. Exit status: 0 every check passed, 1 one
# failed or the host doesn't match, 2 invalid call or files.

require_relative "api_checks"
require_relative "run_smoke_checks"

module StagingSmoke
  API = Suite.new(checks: ApiChecks, name: "api", title: "Live API checks", manual: [], rehearsal_only: true)
end

exit StagingSmoke.run(ARGV.dup, suite: StagingSmoke::API) if $PROGRAM_NAME == __FILE__
