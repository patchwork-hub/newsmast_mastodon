# frozen_string_literal: true

# Synthetic search data, and what search makes of it. Run in the candidate
# host by .github/workflows/upgrade-verification.yml, with search enabled:
#
#   RAILS_ENV=test bin/rails runner search_smoke.rb seed DIR
#   RAILS_ENV=test bin/tootctl search deploy
#   RAILS_ENV=test bin/rails runner search_smoke.rb query DIR
#   RAILS_ENV=test bin/tootctl search deploy --reset-chewy
#   RAILS_ENV=test bin/rails runner search_smoke.rb recheck DIR
#
# seed writes DIR/search-seed.json, query writes DIR/search.json and recheck
# adds to it; script/upgrade/search_check.rb judges the result. Every name is made up. Both only run
# in the test environment, and seed only on a database without posts.

require "json"
require "net/http"

module SearchSmoke
  SEED = "search-seed.json"
  FACTS = "search.json"
  # In every synthetic name and post.
  TERM = "harbor"
  # The fields Newsmast's dashboard writes to Redis for a keyword filter.
  FILTERS = [
    { "keyword" => "forbiddenword", "filter_type" => "both", "is_active" => true },
    { "keyword" => "#harborforbidden", "filter_type" => "hashtag", "is_active" => true },
    { "keyword" => "pausedword", "filter_type" => "both", "is_active" => false }
  ].freeze
  # A hashtag for each writing system, and the start of it that people type.
  # The whole name would prove nothing: Mastodon looks that up in the database.
  LANGUAGES = {
    "japanese" => %w[港町の祭り 港町], "korean" => %w[항구도시 항구], "arabic" => %w[ميناءقديم ميناء],
    "cyrillic" => %w[Гавань Гав], "accented" => %w[éclusière éclu]
  }.freeze
  # Elasticsearch and OpenSearch refuse a record with a longer word than this,
  # in bytes. A Mastodon without a limit of its own accepts such a hashtag.
  SERVER_LIMIT = 32_766

  # Account and hashtag search fall back to the database when the search
  # server fails, which would hide a broken index.
  module NoFallback
    def from_database = raise("#{self.class.name} fell back to the database")
  end

  module_function

  def seed(dir)
    abort "The database already has posts; use a new one" if Status.exists?

    Chewy.strategy(:bypass) do
      redis = Object.new.extend(Redisable).redis
      FILTERS.each_with_index { |filter, id| redis.hset("content_filters", id.to_s, filter.to_json) }
      NewsmastMastodon::ServerSetting.find_or_initialize_by(name: "Content filters").update!(value: true)

      accounts = { "viewer" => "Synthetic Viewer", "author" => "Harbor Author", "banned_author" => "Harbor Forbiddenword" }.to_h do |label, name|
        account = Account.new(username: "smoke_#{label}", display_name: name, discoverable: true, indexable: true)
        User.create!(email: "smoke_#{label}@example.com", password: SecureRandom.base58(24), account: account, agreement: true,
                     bypass_registration_checks: true, confirmed_at: Time.now.utc).update_columns(approved: true)
        [ label, account ]
      end
      tags = { "allowed_tag" => "harborside", "banned_tag" => "harborforbidden", "boundary_tag" => name_of(limit) }
      LANGUAGES.each { |language, (name, _)| tags["#{language}_tag"] = name }
      tags = tags.transform_values { |name| Tag.create!(name: name, display_name: name) }
      # Hashtags from before Mastodon had a limit, which no validation stops.
      tags["old_long_tag"] = old_tag(name_of(limit + 1))
      tags["old_immense_tag"] = old_tag(name_of(SERVER_LIMIT + 1, "z"))

      author = accounts["author"]
      # First, so that the posts after them are lost if one stops the import.
      old = %w[old_long old_immense].to_h { |label| [ label, post(author, "Synthetic harbor archive", tags: [ tags["#{label}_tag"] ]) ] }
      tagged = [ "boundary", *LANGUAGES.keys ].to_h { |label| [ label, post(author, "Synthetic post, tagged", tags: [ tags["#{label}_tag"] ]) ] }
      statuses = {
        "allowed" => post(author, "Synthetic harbor notes", tags: [ tags["allowed_tag"] ]),
        "paused_filter" => post(author, "Synthetic harbor notes with pausedword"),
        "banned_text" => post(author, "Synthetic harbor notes with forbiddenword"),
        "banned_hashtag" => post(author, "Synthetic harbor notes, tagged", tags: [ tags["banned_tag"] ]),
        "private" => post(author, "Synthetic harbor notes for followers", visibility: :private)
      }.merge(old, tagged)
      # Its name holds the keyword, so filtering its post bans the account.
      post(accounts["banned_author"], "Synthetic post without the term")

      write(dir, SEED, { "accounts" => accounts, "tags" => tags, "statuses" => statuses }.transform_values { |records| records.transform_values(&:id) })
    end
  end

  def query(dir)
    abort "Search is not enabled; set ES_ENABLED=true" unless Chewy.enabled?
    [ AccountSearchService, TagSearchService ].each { |service| service.prepend(NoFallback) }

    seeded = JSON.parse(File.read(File.join(dir, SEED)))
    facts = { "service" => service, "index_definitions" => indexes.transform_values { |index| !index.specification.changed? },
              "hashtag_limit" => { "characters" => tag_limit, "longer_one_refused" => refused?(name_of(limit + 1, "y")) }, "stages" => {} }
    facts["stages"]["deployed"] = stage(seeded)

    # The same filters on posts written while search is running, when each
    # record is indexed by its own callback instead of the deploy command.
    Chewy.strategy(:urgent) do
      author = Account.find(seeded["accounts"]["author"])
      seeded["statuses"]["late_allowed"] = post(author, "Synthetic harbor evening notes").id
      seeded["statuses"]["late_banned"] = post(author, "Synthetic harbor evening notes with forbiddenword").id
    end
    facts["stages"]["updated"] = stage(seeded)

    # And as a running server does it: changes wait in Redis for the scheduler,
    # which imports them together. An old hashtag that is used again is one.
    Chewy.strategy(:mastodon) do
      author = Account.find(seeded["accounts"]["author"])
      tag = Tag.find(seeded["tags"]["old_immense_tag"])
      Chewy.strategy.current.update(TagsIndex, [ tag ])
      seeded["statuses"]["queued_old"] = post(author, "Synthetic harbor night archive", tags: [ tag ]).id
      seeded["statuses"]["queued_allowed"] = post(author, "Synthetic harbor night notes").id
    end
    facts["queue"] = run_queue
    facts["stages"]["queued"] = stage(seeded)
    facts["created"] = created
    write(dir, SEED, seeded)
    write(dir, FACTS, facts)
  end

  # After the indexes were built again from the database.
  def recheck(dir)
    [ AccountSearchService, TagSearchService ].each { |service| service.prepend(NoFallback) }
    facts = JSON.parse(File.read(File.join(dir, FACTS)))
    before = facts["created"]
    facts["rebuilt_indexes"] = created.select { |name, uuid| uuid != before[name] }.keys
    facts["stages"]["rebuilt"] = stage(JSON.parse(File.read(File.join(dir, SEED))))
    write(dir, FACTS, facts)
  end

  # Mastodon's own limit for the length of a hashtag, or nil.
  def tag_limit
    Tag.validators_on(:name).grep(ActiveModel::Validations::LengthValidator).filter_map { |validator| validator.options[:maximum] }.min
  end

  def limit = tag_limit || SERVER_LIMIT

  def name_of(length, letter = "x") = "harbor".ljust(length, letter)

  def old_tag(name) = Tag.new(name: name, display_name: name).tap { |tag| tag.save!(validate: false) }

  def refused?(name)
    Chewy.strategy(:bypass) { Tag.create!(name: name, display_name: name).destroy! }
    false
  rescue ActiveRecord::RecordInvalid
    true
  end

  # What Mastodon's scheduler makes of the changes that wait in Redis.
  def run_queue
    error = begin
      Scheduler::IndexingScheduler.new.perform
      nil
    rescue StandardError => e
      "#{e.class}: #{e.message}".truncate(300)
    end
    redis = Object.new.extend(Redisable).redis
    { "error" => error, "left" => indexes.values.sum { |index| redis.scard("chewy:queue:#{index.name}") } }
  end

  # Changes when an index is deleted and made again.
  def created = indexes.transform_values { |index| index.client.indices.get(index: index.index_name).values.first.dig("settings", "index", "uuid") }

  # Creates a post and runs the keyword filters on it, as Newsmast's worker
  # does after posting.
  def post(account, text, visibility: :public, tags: [])
    status = Status.create!(account: account, text: text, visibility: visibility, language: "en")
    status.tags << tags
    NewsmastMastodon::BanStatusWorker.new.perform(status.id)
    status
  end

  def stage(seeded)
    labels = seeded.transform_values(&:invert)
    viewer, author = seeded["accounts"].values_at("viewer", "author").map { |id| Account.find(id) }
    {
      "index" => indexes.except("instances").to_h { |name, index| [ name, held(index, labels[name == "public_statuses" ? "statuses" : name]) ] },
      "results" => {
        "accounts for viewer" => search(viewer, :accounts, labels["accounts"]),
        "hashtags for viewer" => search(viewer, :hashtags, labels["tags"]),
        "statuses for viewer" => search(viewer, :statuses, labels["statuses"]),
        "statuses for author" => search(author, :statuses, labels["statuses"])
      }.merge(*LANGUAGES.map do |language, (name, start)|
        { "hashtags in #{language}" => search(viewer, :hashtags, labels["tags"], start),
          "statuses tagged in #{language}" => search(viewer, :statuses, labels["statuses"], "##{name}") }
      end)
    }
  end

  def search(account, type, labels, term = TERM)
    SearchService.new.call(term, account, 20, type: type.to_s).fetch(type).map { |record| label(labels, record.id) }.sort
  end

  # The records an index holds, after making its latest writes visible.
  def held(index, labels)
    index.client.indices.refresh(index: index.index_name)
    response = index.client.search(index: index.index_name, body: { query: { match_all: {} }, size: 1000, _source: false })
    response["hits"]["hits"].map { |hit| label(labels, hit["_id"].to_i) }.sort
  end

  def label(labels, id) = labels.fetch(id, "other:#{id}")

  def indexes
    { "accounts" => AccountsIndex, "instances" => InstancesIndex, "public_statuses" => PublicStatusesIndex, "statuses" => StatusesIndex, "tags" => TagsIndex }
  end

  def service
    root = JSON.parse(Net::HTTP.get(ENV.fetch("ES_HOST", "localhost"), "/", Integer(ENV.fetch("ES_PORT", "9200"))))
    # Only OpenSearch names its distribution.
    { "distribution" => root.dig("version", "distribution") || "elasticsearch", "version" => root.dig("version", "number") }
  end

  def write(dir, name, data)
    File.write(File.join(dir, name), "#{JSON.pretty_generate(data)}\n")
    puts "Wrote #{name}."
  end
end

abort "search_smoke.rb only runs with RAILS_ENV=test" unless Rails.env.test?
phase, dir = ARGV
abort "Usage: bin/rails runner search_smoke.rb seed|query|recheck DIR" unless %w[seed query recheck].include?(phase) && dir && File.directory?(dir)
SearchSmoke.public_send(phase, dir)
