# frozen_string_literal: true

# Synthetic search data, and what search makes of it. Run in the candidate
# host by .github/workflows/upgrade-verification.yml, with search enabled:
#
#   RAILS_ENV=test bin/rails runner search_smoke.rb seed DIR
#   RAILS_ENV=test bin/tootctl search deploy
#   RAILS_ENV=test bin/rails runner search_smoke.rb query DIR
#
# seed writes DIR/search-seed.json and query writes DIR/search.json, which
# script/upgrade/search_check.rb judges. Every name is made up. Both only run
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
      tags = { "allowed_tag" => "harborside", "banned_tag" => "harborforbidden" }.transform_values { |name| Tag.create!(name: name) }

      author = accounts["author"]
      statuses = {
        "allowed" => post(author, "Synthetic harbor notes", tags: [ tags["allowed_tag"] ]),
        "paused_filter" => post(author, "Synthetic harbor notes with pausedword"),
        "banned_text" => post(author, "Synthetic harbor notes with forbiddenword"),
        "banned_hashtag" => post(author, "Synthetic harbor notes, tagged", tags: [ tags["banned_tag"] ]),
        "private" => post(author, "Synthetic harbor notes for followers", visibility: :private)
      }
      # Its name holds the keyword, so filtering its post bans the account.
      post(accounts["banned_author"], "Synthetic post without the term")

      write(dir, SEED, { "accounts" => accounts, "tags" => tags, "statuses" => statuses }.transform_values { |records| records.transform_values(&:id) })
    end
  end

  def query(dir)
    abort "Search is not enabled; set ES_ENABLED=true" unless Chewy.enabled?
    [ AccountSearchService, TagSearchService ].each { |service| service.prepend(NoFallback) }

    seeded = JSON.parse(File.read(File.join(dir, SEED)))
    facts = { "service" => service, "index_definitions" => indexes.transform_values { |index| !index.specification.changed? }, "stages" => {} }
    facts["stages"]["deployed"] = stage(seeded)

    # The same filters on posts written while search is running, when each
    # record is indexed by its own callback instead of the deploy command.
    Chewy.strategy(:urgent) do
      author = Account.find(seeded["accounts"]["author"])
      seeded["statuses"]["late_allowed"] = post(author, "Synthetic harbor evening notes").id
      seeded["statuses"]["late_banned"] = post(author, "Synthetic harbor evening notes with forbiddenword").id
    end
    facts["stages"]["updated"] = stage(seeded)
    write(dir, FACTS, facts)
  end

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
      }
    }
  end

  def search(account, type, labels)
    SearchService.new.call(TERM, account, 20, type: type.to_s).fetch(type).map { |record| label(labels, record.id) }.sort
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
abort "Usage: bin/rails runner search_smoke.rb seed|query DIR" unless %w[seed query].include?(phase) && dir && File.directory?(dir)
SearchSmoke.public_send(phase, dir)
