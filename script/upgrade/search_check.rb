# frozen_string_literal: true

require_relative "verification"

# Decides whether search still indexes and returns the right records, from
# what script/upgrade/search_smoke.rb saw. The records are its synthetic ones,
# named by label. Pure logic: script/ci/check_verification.rb reads the files.
module SearchCheck
  STEPS = {
    "search-service" => :infrastructure, "gem-install" => :check, "database" => :check, "search-seed" => :check,
    "search-deploy" => :check, "search-query" => :check, "search-rebuild" => :check, "search-recheck" => :check
  }.freeze

  INDEXES = %w[accounts instances public_statuses statuses tags].freeze

  # The writing systems search_smoke.rb has a hashtag and a post for.
  LANGUAGES = %w[japanese korean arabic cyrillic accented].freeze

  BANNED = %w[banned_text banned_hashtag].freeze
  # Posts for everyone from before the search server was set up. The old ones
  # have a hashtag that is too long, and are found without it.
  DEPLOYED = (%w[allowed paused_filter boundary old_long old_immense] + LANGUAGES).freeze
  UPDATED = (DEPLOYED + %w[late_allowed]).freeze
  QUEUED = (UPDATED + %w[queued_old queued_allowed]).freeze

  # What must be in the indexes and results once these posts are indexed.
  # index: what each index must and must not hold; other records are ignored.
  # results: exactly what each search must return.
  def self.expected(posts, banned)
    # The posts with the word that is searched for.
    found = posts - LANGUAGES - %w[boundary]
    {
      "index" => {
        "accounts" => { "with" => %w[author viewer], "without" => %w[banned_author] },
        "tags" => { "with" => %w[allowed_tag boundary_tag] + LANGUAGES.map { |language| "#{language}_tag" },
                    "without" => %w[banned_tag old_long_tag old_immense_tag] },
        "public_statuses" => { "with" => posts, "without" => banned + %w[private] },
        "statuses" => { "with" => posts + %w[private], "without" => banned }
      },
      "results" => {
        "accounts for viewer" => %w[author],
        "hashtags for viewer" => %w[allowed_tag boundary_tag],
        "statuses for viewer" => found,
        "statuses for author" => found + %w[private]
      }.merge(*LANGUAGES.map { |language| { "hashtags in #{language}" => [ "#{language}_tag" ], "statuses tagged in #{language}" => [ language ] } })
    }
  end

  # deployed: after `tootctl search deploy`, which imports the database.
  # updated: after more posts were written and filtered with search running.
  # queued: after the scheduler indexed changes that waited together.
  # rebuilt: after all indexes were deleted and deployed again.
  EXPECTED = {
    "deployed" => expected(DEPLOYED, BANNED),
    "updated" => expected(UPDATED, BANNED + %w[late_banned]),
    "queued" => expected(QUEUED, BANNED + %w[late_banned]),
    "rebuilt" => expected(QUEUED, BANNED + %w[late_banned])
  }.freeze

  module_function

  # facts: the JSON search_smoke.rb wrote, or nil.
  def check(steps:, facts:)
    findings = Verification.steps(STEPS, steps)
    queried = steps["search-query"].is_a?(Hash) && steps["search-query"]["exit_code"] == 0
    findings += queried ? records(facts) : []
    service = facts.is_a?(Hash) ? facts["service"] : nil
    Verification::Result.new(findings, [], { "service" => service }.merge(%w[hashtag_limit queue stages].to_h { |key| [ key, facts.is_a?(Hash) ? facts[key] : nil ] }))
  end

  def records(facts)
    return [ Verification.failed("The search step left no results") ] unless facts.is_a?(Hash) && facts["stages"].is_a?(Hash)

    messages = []
    messages << "The search server did not report its version" if facts.dig("service", "version").to_s.empty?
    current = facts["index_definitions"]
    (INDEXES - (current.is_a?(Hash) ? current.select { |_, up_to_date| up_to_date == true }.keys : [])).each do |name|
      messages << "The #{name} index was not created with the installed definition"
    end
    messages += limit(facts["hashtag_limit"]) + queue(facts["queue"])
    messages += (INDEXES - Array(facts["rebuilt_indexes"])).map { |name| "The #{name} index was not built again" }
    EXPECTED.each { |stage, expected| messages += stage(stage, expected, facts["stages"][stage]) }
    messages.map { |message| Verification.failed(message) }
  end

  def limit(found)
    found = {} unless found.is_a?(Hash)
    messages = []
    messages << "Mastodon has no limit for the length of a hashtag" unless found["characters"].is_a?(Integer)
    messages << "A hashtag longer than the limit was accepted" unless found["longer_one_refused"] == true
    messages
  end

  def queue(found)
    return [ "The scheduler's queue was not read" ] unless found.is_a?(Hash) && found["left"].is_a?(Integer)

    messages = []
    messages << "The scheduler could not index the waiting changes: #{found['error']}" if found["error"]
    messages << "#{found['left']} changes still wait to be indexed" if found["left"].positive?
    messages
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
