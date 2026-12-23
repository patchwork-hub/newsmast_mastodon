# frozen_string_literal: true

require "json"
require "open3"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/staging/run_smoke_checks"

# A Mastodon in memory, with just what the checks use. `broken` makes it
# misbehave in one way. It answers like the real one only as far as these
# specs need; .github/workflows/staging-smoke.yml runs the checks on a real host.
class FakeStagingHost
  attr_reader :requests, :statuses, :drafts

  def initialize(accounts, version: "4.7.7", domain: "staging.example.com", broken: nil)
    @people = accounts["accounts"]
    @accounts = accounts
    @version = version
    @domain = domain
    @broken = broken
    @requests = []
    @statuses = {}
    @drafts = {}
    @keys = {}
    @sessions = {}
    @next_id = 0
  end

  def call(verb, path, headers, body)
    @requests << [ verb, path, headers, body ]
    path, query = path.split("?", 2)
    query = URI.decode_www_form(query.to_s).to_h
    data = headers["Content-Type"] == "application/json" ? JSON.parse(body) : URI.decode_www_form(body.to_s).to_h
    label, = @people.find { |_, person| headers["Authorization"] == "Bearer #{person['token']}" }
    route(verb, path, query, data, label, headers)
  end

  private

  def answer(code, body = {}, cookie: nil)
    StagingSmoke::Response.new(code: code, headers: { "set-cookie" => cookie ? [ "#{cookie}; path=/; secure" ] : [] }, body: body.is_a?(String) ? body : JSON.generate(body))
  end

  def route(verb, path, query, data, label, headers)
    case [ verb, path ]
    in [ "GET", "/api/v2/instance" ] then answer(200, { "version" => @version, "domain" => @domain })
    in [ "GET", "/auth/sign_in" ]
      answer(200, %(<meta name="csrf-token" content="x"><form class="f" action="/auth/sign_in" method="post"><input type="hidden" name="authenticity_token" value="a&amp;b" /></form>), cookie: "_session=anonymous")
    in [ "POST", "/auth/sign_in" ] then sign_in(data, headers)
    in [ "GET", "/settings/profile" ] then answer(session(headers) ? 200 : 302)
    in [ "GET", "/admin/dashboard" ] then answer(session(headers) == "admin" ? 200 : 302)
    in [ "POST", "/oauth/token" ]
      person = @people.values.find { |one| one["email"] == data["username"] && (one["password"] == data["password"] || @broken == :any_password) }
      person ? answer(200, { "access_token" => person["token"] }) : answer(401, { "error" => "no" })
    in [ _, _ ] if label.nil? then answer(401, { "error" => "The access token is invalid" })
    in [ "GET", "/api/v1/accounts/verify_credentials" ] then answer(200, { "id" => @people[label]["id"] })
    in [ "GET", "/api/v1/admin/accounts" ] then label == "admin" || @broken == :open_admin ? answer(200, []) : answer(403)
    in [ "POST", "/api/v1/statuses" ] then create_status(data, headers["Idempotency-Key"])
    in [ "GET", "/api/v1/timelines/home" ] then answer(200, @broken == :no_sidekiq ? [] : @statuses.values)
    in [ "GET", %r{\A/api/v1/timelines/|/statuses\z} ] then answer(200, @statuses.values)
    in [ "GET", "/api/v2/search" ] then search(query)
    in [ "POST", %r{/follow\z} ] then answer(200)
    in [ _, %r{\A/api/v1/drafted_statuses} ] then draft(verb, path, data)
    in [ _, %r{\A/api/v1/statuses/} ] then status(verb, path, data)
    end
  end

  def session(headers) = @sessions[headers["Cookie"].to_s[/_session=(\w+)/, 1]]

  def sign_in(data, headers)
    label, = @people.find { |_, person| person.values_at("email", "password") == data.values_at("user[email]", "user[password]") }
    return answer(422) unless label && data["authenticity_token"] == "a&b" && headers["Cookie"] == "_session=anonymous"

    @sessions["s#{label}"] = label
    answer(303, "", cookie: "_session=s#{label}")
  end

  def new_id = (@next_id += 1).to_s

  def create_status(data, key = nil)
    return answer(200, @keys[key]) if key && @keys[key] && @broken != :double_post

    status = { "id" => new_id, "content" => "<p>#{data['status']}</p>", "visibility" => data["visibility"], "local_only" => data["local_only"], "edited_at" => nil, "versions" => 1 }
    if data["quoted_status_id"]
      quoted = @statuses[data["quoted_status_id"]]
      status["quote"] = { "quoted_status" => @broken == :bare_quote ? quoted.except("local_only") : quoted }
    end
    @keys[key] = status if key
    @statuses[status["id"]] = status
    answer(200, status)
  end

  def status(verb, path, data)
    status = @statuses[path.split("/")[4]] || (return answer(404))
    return answer(200, Array.new(status["versions"]) { {} }) if path.end_with?("/history")

    case verb
    when "PUT"
      status.merge!("content" => data["status"], "edited_at" => "now", "versions" => 2)
      status["local_only"] = false if @broken == :edit_federates
    when "DELETE"
      return answer(503) if @broken == :no_delete

      @statuses.delete(status["id"])
    end
    answer(200, status)
  end

  def draft(verb, path, data)
    id = path.split("/")[4]
    return answer(404) if id && !@drafts.key?(id)

    @drafts.delete(id) if verb != "GET" && !(@broken == :draft_stays && path.end_with?("/publish"))
    return create_status(data) if path.end_with?("/publish")
    return answer(200) if verb == "DELETE"
    return answer(200, id ? @drafts[id] : [ { "date" => "today", "datas" => @drafts.values } ]) if verb == "GET"

    draft = { "id" => new_id, "params" => { "text" => data["status"] } }
    answer(200, @drafts[draft["id"]] = draft)
  end

  def search(query)
    results =
      case query["type"]
      when "accounts" then @people.values.select { |person| person["username"].include?(query["q"]) }.map { |person| { "id" => person["id"] } }
      when "statuses" then @statuses.values.select { |status| status["content"].include?(query["q"]) }
      when "hashtags"
        tags = @statuses.values.flat_map { |status| status["content"].scan(/#(\w+)/).flatten }
        # Like Mastodon's index, which splits a term between letters and digits.
        terms = query["q"].scan(/\d+|\D+/)
        tags.select { |tag| tag == query["q"] || (@broken != :whole_hashtags && terms.all? { |term| tag.start_with?(term) }) }.map { |tag| { "name" => tag } }
      end
    answer(200, { query["type"] => results })
  end
end

RSpec.describe StagingSmoke do
  around { |example| Dir.mktmpdir { |dir| @dir = File.realpath(dir); example.run } }

  let(:out) { StringIO.new }
  let(:now) { Time.utc(2026, 12, 16, 12) }
  let(:gem_root) { File.join(@dir, "gem").tap { |path| tagged_repository(path) } }
  let(:accounts) do
    people = %w[author viewer admin].each_with_index.to_h do |label, index|
      [ label, { "id" => "90#{index}", "username" => "smoke_#{label}_1a2b", "email" => "smoke_#{label}_1a2b@example.com",
                 "password" => "password-of-#{label}", "token" => "token-of-#{label}" } ]
    end
    { "schema_version" => 1, "domain" => "staging.example.com", "client_id" => "client", "client_secret" => "secret-of-client", "accounts" => people }
  end
  let(:deployment) do
    { "environment" => "staging", "url" => "https://staging.example.com", "mastodon_version" => "4.7.7", "gem_tag" => "v4.7.7.1",
      "host_revision" => "c" * 40, "approved_by" => "@operator", "approved_at" => "2026-12-16T10:00:00Z" }
  end
  let(:revision) do
    { "schema_version" => 1, "recorded_at" => "2026-12-16T11:00:00Z", "local_domain" => "staging.example.com", "web_domain" => "staging.example.com",
      "mastodon_version" => "4.7.7", "host_revision" => "c" * 40, "gem_version" => "4.7.7.1", "files_installed" => true, "pending_migrations" => 0,
      "gem_source" => { "type" => "git", "tag" => "v4.7.7.1", "revision" => git(gem_root, "rev-parse", "v4.7.7.1") },
      "features" => { "search_server" => true, "channel_login" => false, "local_feed" => "public" } }
  end

  def git(repo, *args)
    text, status = Open3.capture2e("git", "-C", repo, "-c", "user.name=spec", "-c", "user.email=spec@example.test", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args)
    raise text unless status.success?

    text.strip
  end

  def tagged_repository(path)
    Dir.mkdir(path)
    git(path, "init", "-q")
    git(path, "commit", "-q", "--allow-empty", "-m", "Release")
    git(path, "tag", "-a", "v4.7.7.1", "-m", "Release")
  end

  def run_checks(host = FakeStagingHost.new(accounts), deployment: self.deployment, revision: self.revision, accounts: self.accounts)
    @host = host
    files = { "deployment" => deployment, "revision" => revision, "accounts" => accounts }.flat_map do |name, data|
      path = File.join(@dir, "#{name}.json")
      File.write(path, data.is_a?(String) ? data : JSON.generate(data))
      [ "--#{name}", path ]
    end
    client = StagingSmoke::Client.new("https://staging.example.com", transport: host.method(:call))
    # Waiting costs nothing here: each pause moves the clock.
    clock = 0
    allow(Process).to receive(:clock_gettime) { clock }
    described_class.run([ *files, "--out", File.join(@dir, "out"), "--gem-root", gem_root ], out: out, client: client, sleeper: ->(seconds) { clock += seconds }, now: now)
  end

  def report = JSON.parse(File.read(File.join(@dir, "out/smoke.json")))
  def result(id) = report["checks"].find { |check| check["id"] == id }
  def failed = report["checks"].select { |check| check["status"] == "failed" }.map { |check| check["id"] }

  it "passes on the approved deployment and removes what it posted" do
    expect(run_checks).to eq(0), out.string

    expect(report).to include("kind" => "staging", "verdict" => "passed", "mismatches" => [], "notices" => [])
    expect(report["checks"].map { |check| check["status"] }.tally).to eq("passed" => StagingSmoke::Checks::ALL.size)
    expect([ @host.statuses, @host.drafts ]).to all(be_empty)
    expect(File.read(File.join(@dir, "out/smoke.md"))).to include("approved by @operator", "Still to check by hand", "- [ ] Federation both ways")
  end

  it "posts nothing that a relay would pass on" do
    run_checks
    posts = @host.requests.select { |verb, path| verb == "POST" && path.match?(%r{statuses(/\d+/publish)?\z}) }.map { |request| JSON.parse(request.last) }

    expect(posts.size).to be > 8
    expect(posts).to all(satisfy { |post| post["visibility"] == "unlisted" || (post["visibility"] == "public" && post["local_only"] == true) })
  end

  it "keeps passwords and tokens out of the report and the output" do
    leaky = Class.new(FakeStagingHost) do
      def call(verb, path, headers, body) = path.start_with?("/api/v1/statuses") ? StagingSmoke::Response.new(code: 500, headers: {}, body: "failed for #{headers['Authorization']}") : super
    end
    expect(run_checks(leaky.new(accounts))).to eq(1)

    text = Dir[File.join(@dir, "out/*")].map { |path| File.read(path) }.join + out.string
    expect(text).to include("failed for Bearer [REDACTED]")
    expect(text).not_to match(/(?:password|token|secret)-of-/)
  end

  it "keeps a host's answer inside its table cell" do
    odd = Class.new(FakeStagingHost) do
      def call(verb, path, headers, body) = path.end_with?("/follow") ? StagingSmoke::Response.new(code: 500, headers: {}, body: "a|b \\| c\nd") : super
    end
    expect(run_checks(odd.new(accounts))).to eq(1)

    row = File.readlines(File.join(@dir, "out/smoke.md"), chomp: true).grep(/home feed/).first
    expect(row).to end_with('answered 500: a\|b \\\\\| c d |')
  end

  describe "the deployment" do
    {
      "another Mastodon" => [ {}, { "mastodon_version" => "4.7.6" }, "The installed Mastodon is \"4.7.6\"" ],
      "another host commit" => [ {}, { "host_revision" => "d" * 40 }, "The host's commit is" ],
      "an unknown host commit" => [ {}, { "host_revision" => nil }, "The host's commit is nil" ],
      "another engine version" => [ {}, { "gem_version" => "4.7.7.0" }, "The engine is \"4.7.7.0\"" ],
      "a local engine" => [ {}, { "gem_source" => { "type" => "path" } }, "not from the tag v4.7.7.1" ],
      "a moved tag" => [ {}, { "gem_source" => { "type" => "git", "tag" => "v4.7.7.1", "revision" => "e" * 40 } }, "which isn't v4.7.7.1" ],
      "another server" => [ {}, { "web_domain" => "other.example.com" }, "The recorded host's web domain" ],
      "pending migrations" => [ {}, { "pending_migrations" => 2 }, "Pending migrations is 2" ],
      "missing gem files" => [ {}, { "files_installed" => false }, "newsmast_mastodon:install has not run" ],
      "a record from before the approval" => [ { "approved_at" => "2026-12-16T11:30:00Z" }, {}, "before the deployment was approved" ],
      "an old record" => [ { "approved_at" => "2026-12-14T10:00:00Z" }, { "recorded_at" => "2026-12-15T11:00:00Z" }, "record it again" ]
    }.each do |name, (approved, recorded, message)|
      it "blocks every check on #{name}, without using the accounts" do
        expect(run_checks(deployment: deployment.merge(approved), revision: revision.merge(recorded))).to eq(1)

        expect(report["mismatches"].join("\n")).to include(message)
        expect(report["checks"].map { |check| check["status"] }.uniq).to eq([ "blocked" ])
        expect(@host.requests.map { |verb, path, headers, body| [ verb, path, headers["Authorization"], body ] }).to eq([ [ "GET", "/api/v2/instance", nil, nil ] ])
      end
    end

    it "blocks when the running Mastodon is another version than the installed one" do
      expect(run_checks(FakeStagingHost.new(accounts, version: "4.7.6"))).to eq(1)
      expect(report["mismatches"]).to eq([ 'The running Mastodon is "4.7.6", expected "4.7.7"' ])
    end

    it "says why the host couldn't be reached" do
      down = Object.new.tap { |host| def host.call(*) = raise(Errno::ECONNREFUSED, "staging.example.com") }
      expect(run_checks(down)).to eq(1)
      expect(report["mismatches"].first).to include("/api/v2/instance didn't answer with an instance: Connection refused")
    end

    it "accepts the tag's commit, and build metadata in the version" do
      commit = revision.merge("mastodon_version" => "4.7.7+staging", "gem_source" => revision["gem_source"].merge("revision" => git(gem_root, "rev-parse", "v4.7.7.1^{commit}")))
      expect(run_checks(FakeStagingHost.new(accounts, version: "4.7.7+staging"), revision: commit)).to eq(0), out.string
    end

    it "blocks accounts that were made on another host" do
      expect(run_checks(accounts: accounts.merge("domain" => "other.example.com"))).to eq(1)
      expect(report["mismatches"]).to eq([ "The accounts were made on other.example.com, not here" ])
    end

    {
      "production" => { "environment" => "production" },
      "no approval" => { "approved_by" => "" },
      "plain HTTP" => { "url" => "http://staging.example.com" },
      "a release for another Mastodon" => { "gem_tag" => "v4.7.6.0" },
      "an abbreviated commit" => { "host_revision" => "cccccccc" }
    }.each do |name, change|
      it "refuses #{name} before contacting the host" do
        expect(run_checks(deployment: deployment.merge(change))).to eq(2)
        expect(out.string).to start_with("::error::")
        expect(@host.requests).to be_empty
      end
    end

    it "rehearses only on this machine, and says so in the report" do
      rehearsal = { "environment" => "rehearsal", "url" => "https://staging.example.com", "mastodon_version" => "4.7.7" }
      expect(run_checks(deployment: rehearsal)).to eq(2)

      local = revision.merge("local_domain" => "localhost:3000", "web_domain" => "localhost:3000", "gem_version" => "4.7.7.0", "gem_source" => { "type" => "path" })
      host = FakeStagingHost.new(accounts, domain: "localhost:3000")
      expect(run_checks(host, deployment: rehearsal.merge("url" => "http://localhost:3000"), revision: local, accounts: accounts.merge("domain" => "localhost:3000"))).to eq(0), out.string
      expect(report["kind"]).to eq("rehearsal")
      expect(result("fix-partial-hashtag")["status"]).to eq("passed")
      expect(File.read(File.join(@dir, "out/smoke.md"))).to include("not a staging result")
    end
  end

  describe "a problem on the host" do
    {
      any_password: "app-login", double_post: "duplicate", draft_stays: "draft", edit_federates: "local-only",
      no_sidekiq: "home-feed", open_admin: "admin", whole_hashtags: "fix-partial-hashtag", bare_quote: "fix-quote-local-only"
    }.each do |problem, id|
      it "fails only #{id} for #{problem}" do
        expect(run_checks(FakeStagingHost.new(accounts, broken: problem))).to eq(1)
        expect(failed).to eq([ id ])
        expect(out.string).to include("::error::#{result(id)['title']}")
      end
    end

    it "reports posts it couldn't remove, and not as a failed check" do
      expect(run_checks(FakeStagingHost.new(accounts, broken: :no_delete))).to eq(0)
      expect(report["notices"].join).to include("Not removed: statuses")
    end
  end

  # Mastodon fills the search index once a minute. A check that posts only when
  # its turn comes would wait for a whole minute of its own.
  describe "with a search index that is filled once a minute" do
    let(:slow_host) do
      Class.new(FakeStagingHost) do
        def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        def create_status(*)
          super.tap { |response| (@created_at ||= {})[response.json["id"]] ||= now if response.code == 200 }
        end

        def search(query)
          everything = @statuses
          @statuses = everything.select { |id, _status| @created_at.fetch(id) < now.div(60) * 60 }
          super
        ensure
          @statuses = everything
        end
      end
    end

    it "waits for the index once, not once per search check" do
      expect(run_checks(slow_host.new(accounts))).to eq(0), out.string
      expect(report["checks"].sum { |check| check["seconds"] }).to be_between(57, 66)
    end

    it "fails only the search check whose post was refused" do
      refusing = Class.new(slow_host) do
        def create_status(data, *) = data["status"].include?("searchable") ? answer(503) : super
      end
      expect(run_checks(refusing.new(accounts))).to eq(1)
      expect(failed).to eq([ "search-post" ])
      expect(result("search-post")["detail"]).to include("answered 503")
    end
  end

  it "says why a check doesn't apply" do
    features = { "search_server" => false, "channel_login" => true, "local_feed" => "disabled" }
    git(gem_root, "tag", "-a", "v4.7.7.0", "-m", "Release")
    older = revision.merge("gem_version" => "4.7.7.0", "features" => features, "gem_source" => { "type" => "git", "tag" => "v4.7.7.0", "revision" => git(gem_root, "rev-parse", "v4.7.7.0") })
    expect(run_checks(deployment: deployment.merge("gem_tag" => "v4.7.7.0"), revision: older)).to eq(0), out.string

    skipped = report["checks"].select { |check| check["status"] == "not_applicable" }
    expect(skipped.map { |check| check["id"] }).to eq(%w[app-login local-feed search-post fix-partial-hashtag fix-quote-local-only])
    expect(skipped.map { |check| check["detail"] }).to all(match(/\w/))
    expect(result("web-login")["detail"]).to eq("signed in as admin")
  end

  it "rejects a wrong call without quoting the files" do
    expect(run_checks(accounts: "{token-of-author")).to eq(2)
    expect(run_checks(accounts: { "accounts" => {} })).to eq(2)
    expect(described_class.run([], out: out)).to eq(2)
    expect(out.string).to include("accounts.json is not valid JSON", "must come from smoke_accounts.rb", "--deployment")
    expect(out.string).not_to include("token-of-author")
  end

  it "has a rehearsal that can't write anywhere and never uploads the accounts" do
    text = File.read(File.expand_path("../../../.github/workflows/staging-smoke.yml", __dir__))
    workflow = YAML.safe_load(text, aliases: true)
    upload = workflow.dig("jobs", "rehearse", "steps").find { |step| step["uses"].to_s.start_with?("actions/upload-artifact") }

    expect(workflow["permissions"]).to eq("contents" => "read")
    expect(text).not_to include("secrets.")
    expect(upload.dig("with", "path").split).to eq([ "${{", "runner.temp", "}}/smoke", "${{", "env.LOGS", "}}" ])
  end
end
