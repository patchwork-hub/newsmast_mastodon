# frozen_string_literal: true

require_relative "verification"

# Decides whether search still indexes and returns the right records, from
# what script/upgrade/search_smoke.rb saw. The records are its synthetic ones,
# named by label. Pure logic: script/ci/check_verification.rb reads the files.
module SearchCheck
  STEPS = {
    "search-service" => :infrastructure, "gem-install" => :check, "database" => :check, "search-seed" => :check,
    "search-deploy" => :check, "search-query" => :check
  }.freeze

  INDEXES = %w[accounts instances public_statuses statuses tags].freeze

  # deployed: after `tootctl search deploy`, which imports the database.
  # updated: after more posts were written and filtered with search running.
  #
  # index: what each index must and must not hold; other records are ignored.
  # results: exactly what each search must return.
  EXPECTED = {
    "deployed" => {
      "index" => {
        "accounts" => { "with" => %w[author viewer], "without" => %w[banned_author] },
        "tags" => { "with" => %w[allowed_tag], "without" => %w[banned_tag] },
        "public_statuses" => { "with" => %w[allowed paused_filter], "without" => %w[banned_text banned_hashtag private] },
        "statuses" => { "with" => %w[allowed paused_filter private], "without" => %w[banned_text banned_hashtag] }
      },
      "results" => {
        "accounts for viewer" => %w[author],
        "hashtags for viewer" => %w[allowed_tag],
        "statuses for viewer" => %w[allowed paused_filter],
        "statuses for author" => %w[allowed paused_filter private]
      }
    },
    "updated" => {
      "index" => {
        "public_statuses" => { "with" => %w[allowed late_allowed], "without" => %w[banned_text late_banned] },
        "statuses" => { "with" => %w[allowed late_allowed], "without" => %w[banned_text late_banned] }
      },
      "results" => { "statuses for viewer" => %w[allowed late_allowed paused_filter] }
    }
  }.freeze

  module_function

  # facts: the JSON search_smoke.rb wrote, or nil.
  def check(steps:, facts:)
    findings = Verification.steps(STEPS, steps)
    queried = steps["search-query"].is_a?(Hash) && steps["search-query"]["exit_code"] == 0
    findings += queried ? records(facts) : []
    service = facts.is_a?(Hash) ? facts["service"] : nil
    Verification::Result.new(findings, [], { "service" => service, "stages" => facts.is_a?(Hash) ? facts["stages"] : nil })
  end

  def records(facts)
    return [ Verification.failed("The search step left no results") ] unless facts.is_a?(Hash) && facts["stages"].is_a?(Hash)

    messages = []
    messages << "The search server did not report its version" if facts.dig("service", "version").to_s.empty?
    current = facts["index_definitions"]
    (INDEXES - (current.is_a?(Hash) ? current.select { |_, up_to_date| up_to_date == true }.keys : [])).each do |name|
      messages << "The #{name} index was not created with the installed definition"
    end
    EXPECTED.each { |stage, expected| messages += stage(stage, expected, facts["stages"][stage]) }
    messages.map { |message| Verification.failed(message) }
  end

  def stage(name, expected, found)
    return [ "No results for the #{name} stage" ] unless found.is_a?(Hash)

    messages = expected["index"].flat_map do |index, rule|
      held = found.dig("index", index)
      next [ "#{name}: the #{index} index was not read" ] unless held.is_a?(Array)

      (rule["with"] - held).map { |label| "#{name}: #{label} is missing from the #{index} index" } +
        (rule["without"] & held).map { |label| "#{name}: #{label} must not be in the #{index} index" }
    end
    messages + expected["results"].flat_map do |search, labels|
      returned = found.dig("results", search)
      next [ "#{name}: no results for #{search}" ] unless returned.is_a?(Array)

      (labels - returned).map { |label| "#{name}: #{search} did not return #{label}" } +
        (returned - labels).map { |label| "#{name}: #{search} must not return #{label}" }
    end
  end
end
