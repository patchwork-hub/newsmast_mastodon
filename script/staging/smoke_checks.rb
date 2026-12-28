# frozen_string_literal: true

require "securerandom"
require_relative "smoke_client"

module StagingSmoke
  # The smoke checks themselves. Each one uses its own posts, so one failure
  # doesn't decide another. Nothing here reaches other servers: posts are
  # unlisted, which relays don't get, or local-only, and the accounts have no
  # followers elsewhere.
  class Checks
    class Failed < StandardError; end

    # since: the first release with the fix a check is about.
    Check = Struct.new(:id, :title, :since, keyword_init: true)
    ALL = [
      [ "web-login", "Web sign-in accepts the password and rejects a wrong one" ],
      [ "app-login", "App sign-in (password grant) accepts the password and rejects a wrong one" ],
      [ "post", "A post is published and another account can read it" ],
      [ "edit", "An edit changes the post and keeps its history" ],
      [ "draft", "A draft is saved, changed, published and removed" ],
      [ "duplicate", "Submitting a post twice creates it once" ],
      [ "local-only", "A local-only post is marked as such and stays so after an edit" ],
      [ "home-feed", "A followed account's post arrives in the home feed" ],
      [ "local-feed", "A public post appears in the local feed" ],
      [ "profile-feed", "The profile and For You feeds load" ],
      [ "search-account", "Search finds an account" ],
      [ "search-hashtag", "Search finds a new hashtag" ],
      [ "search-post", "Full-text search finds the author's post" ],
      [ "admin", "The admin pages open for an admin only" ],
      [ "fix-partial-hashtag", "Search finds a hashtag by its beginning", "4.7.7.1" ],
      [ "fix-quote-local-only", "A quoted post says whether it is local-only", "4.7.7.1" ]
    ].map { |id, title, since| Check.new(id: id, title: title, since: since) }.freeze

    FEED_WAIT = 60
    # Mastodon adds new records to the search index once a minute.
    INDEX_WAIT = 180
    # The checks that wait for a new post in the search index, and what each posts.
    SEARCHABLE = { "search-hashtag" => :new_hashtag, "search-post" => :new_searchable_post, "fix-partial-hashtag" => :new_hashtag }.freeze
    CONSONANTS = %w[b c d f g h j k l m n p q r s t v w x z].freeze

    attr_reader :notices

    # revision: what deployed_revision.rb recorded. sleeper and clock: for tests.
    def initialize(client, accounts, revision, rehearsal: false, sleeper: method(:sleep), clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
      @client = client
      @accounts = accounts
      @features = revision["features"] || {}
      @gem_version = revision["gem_version"]
      @checkout = rehearsal
      @sleeper = sleeper
      @clock = clock
      @run = SecureRandom.hex(4)
      @created = []
      @notices = []
    end

    def run
      publish_searchable_posts
      self.class::ALL.map { |check| run_check(check) }
    ensure
      clean_up
    end

    private

    def run_check(check)
      started = @clock.call
      status, detail = outcome(check)
      { "id" => check.id, "title" => check.title, "status" => status, "detail" => detail.to_s, "seconds" => (@clock.call - started).round(1) }
    end

    def outcome(check)
      reason = not_applicable(check)
      return [ "not_applicable", reason ] if reason

      [ "passed", send("check_#{check.id.tr('-', '_')}") ]
    rescue Failed, Error => e
      [ "failed", e.message ]
    rescue StandardError => e
      [ "failed", "#{e.class}: #{e.message}" ]
    end

    def not_applicable(check)
      # A checkout has the unreleased fixes, whatever its version says.
      if check.since && !@checkout && Gem::Version.new(@gem_version) < Gem::Version.new(check.since)
        return "the fix is in #{check.since}, and the host has #{@gem_version}"
      end

      case check.id
      when "app-login" then "this host only lets channel admins sign in; check it by hand" if @features["channel_login"]
      when "local-feed" then "the local feed is turned off" if @features["local_feed"] == "disabled"
      when "search-post" then "the host has no search server" unless @features["search_server"]
      end
    end

    # Before the first check, so that one update of the search index serves all
    # of them. Each keeps its own post, and a refused one fails only its check.
    def publish_searchable_posts
      @searchable = ALL.select { |check| SEARCHABLE.key?(check.id) && !not_applicable(check) }.to_h do |check|
        [ check.id, send(SEARCHABLE.fetch(check.id)) ]
      rescue StandardError => e
        [ check.id, e ]
      end
    end

    # What publish_searchable_posts posted for this check.
    def searchable(id)
      @searchable.fetch(id).tap { |posted| raise posted if posted.is_a?(StandardError) }
    end

    # --- The checks. Each returns a detail, or raises Failed. ---

    def check_web_login
      # On channel hosts, accounts without a special role can't sign in.
      labels = @features["channel_login"] ? %w[admin] : %w[author admin]
      labels.each do |label|
        account = @accounts.fetch(label)
        expect(!@client.anonymous.sign_in(account["email"], "wrong-#{SecureRandom.hex(8)}"), "#{label} could sign in with a wrong password")
        expect(@client.anonymous.sign_in(account["email"], account["password"]), "#{label} could not sign in")
      end
      "signed in as #{labels.join(' and ')}"
    end

    def check_app_login
      author = @accounts.fetch("author")
      grant = { "grant_type" => "password", "client_id" => @accounts.fetch("client_id"), "client_secret" => @accounts.fetch("client_secret"),
                "username" => author["email"], "scope" => "read" }
      rejected = @client.anonymous.post("/oauth/token", form: grant.merge("password" => "wrong-#{SecureRandom.hex(8)}"))
      expect([ 400, 401 ].include?(rejected.code), "a wrong password was answered with #{rejected.code}")
      token = call(:post, "/oauth/token", form: grant.merge("password" => author["password"]))["access_token"]
      expect(token.is_a?(String), "no access token was returned")
      expect(call(:get, "/api/v1/accounts/verify_credentials", token: token)["id"] == author["id"], "the token belongs to another account")
      nil
    end

    def check_post
      text = "Synthetic post #{@run}"
      status = publish({ "status" => text })
      seen = call(:get, "/api/v1/statuses/#{status['id']}", as: "viewer")
      expect(seen["content"].to_s.include?(text), "the post doesn't show its text")
      expect(seen["visibility"] == "unlisted", "the post's visibility is #{seen['visibility'].inspect}")
      expect(seen["local_only"] != true, "an ordinary post is marked local-only")
      nil
    end

    def check_edit
      status = publish({ "status" => "Synthetic first version #{@run}" })
      call(:put, "/api/v1/statuses/#{status['id']}", as: "author", json: { "status" => "Synthetic second version #{@run}" })
      seen = call(:get, "/api/v1/statuses/#{status['id']}", as: "viewer")
      expect(seen["content"].to_s.include?("second version #{@run}"), "the post still shows the old text")
      expect(!seen["edited_at"].nil?, "the post isn't marked as edited")
      versions = call(:get, "/api/v1/statuses/#{status['id']}/history", as: "viewer").size
      expect(versions == 2, "the history has #{versions} versions, expected 2")
      nil
    end

    def check_draft
      draft = save_draft(:post, "/api/v1/drafted_statuses", "Synthetic draft #{@run}")
      expect(draft_ids.include?(draft["id"]), "the saved draft isn't listed")
      changed = save_draft(:put, "/api/v1/drafted_statuses/#{draft['id']}", "Synthetic changed draft #{@run}")
      expect(call(:get, "/api/v1/drafted_statuses/#{changed['id']}", as: "author").dig("params", "text") == "Synthetic changed draft #{@run}", "the draft kept its old text")

      text = "Synthetic published draft #{@run}"
      status = call(:post, "/api/v1/drafted_statuses/#{changed['id']}/publish", as: "author", json: { "status" => text, "visibility" => "unlisted" })
      created("statuses", status)
      expect(call(:get, "/api/v1/statuses/#{status['id']}", as: "viewer")["content"].to_s.include?(text), "the published draft doesn't show its text")
      expect(!draft_ids.include?(changed["id"]), "the draft is still listed after publishing")

      other = save_draft(:post, "/api/v1/drafted_statuses", "Synthetic unwanted draft #{@run}")
      call(:delete, "/api/v1/drafted_statuses/#{other['id']}", as: "author")
      expect(!draft_ids.include?(other["id"]), "a deleted draft is still listed")
      nil
    end

    def check_duplicate
      key = { "Idempotency-Key" => "smoke-#{@run}-#{SecureRandom.hex(4)}" }
      first, second = Array.new(2) { publish({ "status" => "Synthetic double submission #{@run}" }, headers: key) }
      expect(first["id"] == second["id"], "the second submission created another post")
      nil
    end

    def check_local_only
      status = publish({ "status" => "Synthetic local-only post #{@run}", "local_only" => true })
      path = "/api/v1/statuses/#{status['id']}"
      expect(call(:get, path, as: "viewer")["local_only"] == true, "the post isn't marked local-only")
      call(:put, path, as: "author", json: { "status" => "Synthetic changed local-only post #{@run}" })
      expect(call(:get, path, as: "viewer")["local_only"] == true, "the post isn't local-only any more after an edit")
      "that it isn't sent to other servers needs a manual check"
    end

    def check_home_feed
      call(:post, "/api/v1/accounts/#{@accounts.dig('author', 'id')}/follow", as: "viewer", json: {})
      status = publish({ "status" => "Synthetic post for followers #{@run}" })
      wait_for(FEED_WAIT, "the post didn't arrive; is Sidekiq running?") { listed?("/api/v1/timelines/home", status) }
      nil
    end

    def check_local_feed
      # Public, so that it belongs in the feed, and local-only, so that relays don't get it.
      status = publish({ "status" => "Synthetic public post #{@run}", "visibility" => "public", "local_only" => true })
      wait_for(FEED_WAIT, "the post isn't in the local feed") { listed?("/api/v1/timelines/public", status, "local" => "true") }
      nil
    end

    def check_profile_feed
      status = publish({ "status" => "Synthetic profile post #{@run}" })
      expect(listed?("/api/v1/accounts/#{@accounts.dig('author', 'id')}/statuses", status), "the post isn't on the profile")
      expect(call(:get, "/api/v1/timelines/for_you_custom_timeline", as: "viewer").is_a?(Array), "the For You feed isn't a list")
      nil
    end

    def check_search_account
      author = @accounts.fetch("author")
      wait_for(index_wait, "the account wasn't found") { found?("accounts", author["username"]) { |account| account["id"] == author["id"] } }
      nil
    end

    def check_search_hashtag
      tag = searchable("search-hashtag")
      wait_for(index_wait, "##{tag} wasn't found") { found?("hashtags", tag) { |result| result["name"] == tag } }
      nil
    end

    def check_search_post
      word, status = searchable("search-post")
      wait_for(index_wait, "the post wasn't found") { found?("statuses", word, as: "author") { |result| result["id"] == status["id"] } }
      nil
    end

    def check_admin
      admin = @accounts.fetch("admin")
      list = { "username" => @accounts.dig("author", "username"), "limit" => "1" }
      path = "/api/v1/admin/accounts"
      expect(call(:get, path, as: "admin", query: list).is_a?(Array), "the admin account list isn't a list")
      denied = @client.get(path, token: @accounts.dig("viewer", "token"), query: list).code
      expect(denied == 403, "an ordinary account got #{denied} from #{path}")

      browser = @client.anonymous
      expect(browser.sign_in(admin["email"], admin["password"]), "the admin could not sign in")
      page = browser.get("/admin/dashboard").code
      expect(page == 200, "the dashboard answered the admin with #{page}")
      visitor = @client.anonymous.get("/admin/dashboard").code
      expect(visitor != 200, "the dashboard opened without signing in")
      nil
    end

    def check_fix_partial_hashtag
      tag = searchable("fix-partial-hashtag")
      wait_for(index_wait, "##{tag} wasn't found as #{tag[0..-4]}") { found?("hashtags", tag[0..-4]) { |result| result["name"] == tag } }
      @features["search_server"] ? nil : "through the database; the fix is about hosts with a search server"
    end

    def check_fix_quote_local_only
      quoted = publish({ "status" => "Synthetic quoted post #{@run}", "local_only" => true })
      quote = publish({ "status" => "Synthetic quote #{@run}", "quoted_status_id" => quoted["id"], "local_only" => true })
      inner = call(:get, "/api/v1/statuses/#{quote['id']}", as: "author").dig("quote", "quoted_status")
      expect(inner.is_a?(Hash), "the post doesn't include the post it quotes")
      expect(inner["local_only"] == true, "the quoted post doesn't say that it is local-only")
      nil
    end

    # --- Helpers ---

    def expect(condition, message) = condition || raise(Failed, message)

    def call(verb, path, as: nil, token: nil, **options)
      token ||= @accounts.dig(as, "token") if as
      response = (token ? @client : @client.anonymous).public_send(verb, path, token: token, **options)
      raise Failed, "#{verb.upcase} #{path} answered #{response.code}: #{response.body.to_s.gsub(/\s+/, ' ')[0, 200]}" unless (200..299).cover?(response.code)

      response.json.nil? ? raise(Failed, "#{verb.upcase} #{path} didn't answer with JSON") : response.json
    end

    def publish(fields, headers: {})
      status = call(:post, "/api/v1/statuses", as: "author", json: { "visibility" => "unlisted", "language" => "en" }.merge(fields), headers: headers)
      created("statuses", status)
    end

    def save_draft(verb, path, text)
      created("drafted_statuses", call(verb, path, as: "author", json: { "status" => text, "visibility" => "unlisted" }))
    end

    def created(kind, record)
      raise Failed, "the answer has no ID" if record["id"].to_s.empty?

      @created |= [ [ kind, record["id"] ] ]
      record
    end

    def draft_ids = call(:get, "/api/v1/drafted_statuses", as: "author").flat_map { |day| day["datas"].map { |draft| draft["id"] } }

    def new_hashtag
      # Short enough that its beginning fits the search index (15 characters).
      # Without digits: the search splits a term between letters and digits,
      # and then finds it only as a whole. Without vowels, so that it
      # can't contain a filtered word.
      tag = "smoke#{Array.new(8) { CONSONANTS.sample(random: SecureRandom) }.join}"
      publish({ "status" => "Synthetic tagged post ##{tag}" })
      tag
    end

    def new_searchable_post
      word = "smokeword#{SecureRandom.hex(4)}"
      [ word, publish({ "status" => "Synthetic searchable post #{word}" }) ]
    end

    def index_wait = @features["search_server"] ? INDEX_WAIT : 10
    def listed?(path, status, query = nil) = call(:get, path, as: "viewer", query: query).any? { |item| item["id"] == status["id"] }

    def found?(type, term, as: "viewer", &)
      call(:get, "/api/v2/search", as: as, query: { "q" => term, "type" => type }).fetch(type).any?(&)
    end

    def wait_for(seconds, message)
      deadline = @clock.call + seconds
      until yield
        raise Failed, "#{message} (waited #{seconds} seconds)" if @clock.call >= deadline

        @sleeper.call(3)
      end
    end

    # Drafts that were changed or published no longer exist, hence 404.
    def clean_up
      left = @created.reverse.filter_map do |kind, id|
        code = @client.delete("/api/v1/#{kind}/#{id}", token: @accounts.dig("author", "token")).code
        "#{kind} #{id} (#{code})" unless (200..299).cover?(code) || code == 404
      rescue StandardError => e
        "#{kind} #{id} (#{e.class})"
      end
      @notices << "Not removed: #{left.join(', ')}. Removing the smoke accounts removes them too." if left.any?
    end
  end
end
