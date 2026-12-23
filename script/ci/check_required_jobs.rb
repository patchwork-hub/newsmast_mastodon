# frozen_string_literal: true

# Used by the `ci-ok` job: fails unless every needed job succeeded or was
# skipped on an event where script/ci/required_jobs.rb allows it.
#
#   NEEDS_JSON='${{ toJson(needs) }}' EVENT_NAME=push ruby script/ci/check_required_jobs.rb

require "json"
require_relative "required_jobs"

needs = begin
  JSON.parse(ENV.fetch("NEEDS_JSON", ""))
rescue JSON::ParserError
  nil
end
event_name = ENV.fetch("EVENT_NAME", "")
abort "::error::EVENT_NAME is not set" if event_name.empty?

result = RequiredJobs.check(needs: needs, event_name: event_name)
result.notices.each { |n| puts "::notice::#{n}" }
if result.ok?
  puts "All required CI jobs passed for this #{event_name} event."
else
  result.errors.each { |e| puts "::error::#{e}" }
  exit 1
end
