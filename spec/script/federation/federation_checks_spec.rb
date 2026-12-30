# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/federation/run_federation_checks"

# Two servers in memory with the proxy's log between them. `broken` makes them
# misbehave in one way. .github/workflows/staging-smoke.yml runs the checks on
# two real ones.
class FakeServers
  HOME_AGENT = "http.rb (Mastodon/4.7.7; +https://home.test/)"
  AWAY_AGENT = "http.rb (Mastodon/4.7.7; +https://away.test/)"

  attr_reader :log

  def initialize(broken) = (@broken, @posts, @media, @copies, @log = broken, [], [], [], [])

  def home(verb, path, headers, body)
    data = headers["Content-Type"] == "application/json" ? JSON.parse(body) : body
    answer =
      case [ verb, path ]
      in [ "POST", "/api/v2/media" ] then upload(data)
      in [ "POST", "/api/v1/statuses" ] then create(data, headers["Authorization"])
      in [ "POST", %r{/(\d+)/reblog\z} ] then boost(find(Regexp.last_match(1)))
      in [ "PUT", %r{/(\d+)\z} ] then edit(find(Regexp.last_match(1)), data["status"])
      in [ "DELETE", %r{/(\d+)\z} ] then delete(find(Regexp.last_match(1)))
      end
    StagingSmoke::Response.new(code: 200, headers: {}, body: JSON.generate(answer))
  end

  def away(verb, path, _headers, _body)
    query = URI.decode_www_form(path.split("?", 2)[1].to_s).to_h
    answer =
      case path
      when %r{/search} then query["type"] == "accounts" ? { "accounts" => [ { "id" => "7" } ] } : { "statuses" => resolve(query["q"]) }
      when %r{/relationships} then [ { "following" => @broken != :not_accepted } ]
      when %r{/timelines/home} then @copies.map { |copy| { "content" => "<p>#{copy['text']}</p>" } }
      else {}
      end
    raise "unexpected #{verb} #{path}" if answer == {} && verb != "POST"

    StagingSmoke::Response.new(code: 200, headers: {}, body: JSON.generate(answer))
  end

  def state(name)
    posts = name == :home ? @posts.reject { |post| post["other"] } : @copies
    media = name == :home ? @media : (@away_media || [])
    { "drained" => @broken != :busy, "sidekiq" => @broken == :no_sidekiq ? 0 : 1, "author" => true, "posts" => posts, "media" => media,
      "retrying" => @broken == :retrying ? [ "ActivityPub::DeliveryWorker" ] : [] }
  end

  private

  def find(id) = @posts.find { |post| post["id"] == id }

  def upload(body)
    description = body[/name="description"\r\n\r\n(.*?)\r\n/, 1]
    @media << { "id" => "m#{@media.size}", "description" => description, "url" => "https://home.test/system/#{@media.size}.png", "remote_url" => "" }
    @media.last
  end

  def create(data, token)
    id = (@posts.size + 1).to_s
    post = { "id" => id, "uri" => "https://home.test/posts/#{id}", "url" => "https://home.test/@author/#{id}", "text" => data["status"], "in_reply_to_id" => data["in_reply_to_id"],
             "local_only" => (data["local_only"] unless @broken == :ignored), "deleted" => false, "boost" => false, "other" => token.end_with?("viewer"),
             "media_attachments" => @media.select { |one| data["media_ids"].include?(one["id"]) } }
    @posts << post
    send_out(post) unless post["other"] || (post["local_only"] && @broken != :sent)
    request("away.test", "/inbox", "202", HOME_AGENT, post["text"]) if post["local_only"] && @broken == :sent_unstored
    post
  end

  def send_out(post)
    return if @broken == :cut || (@broken == :cut_late && post["text"].include?("last"))

    request("away.test", "/inbox", "202", HOME_AGENT, JSON.generate(post))
    @copies << post.slice("uri", "text", "deleted", "boost")
    post["media_attachments"].each do |one|
      request("home.test", URI(one["url"]).path, "200", AWAY_AGENT)
      (@away_media ||= []) << { "description" => one["description"], "remote_url" => one["url"] }
    end
  end

  def copy(post) = @copies.find { |one| one["uri"] == post["uri"] }

  def edit(post, text)
    post["text"] = text
    copy(post)["text"] = text if copy(post) && @broken != :lost_edit
    request("away.test", "/inbox", "202", HOME_AGENT, text) if post["local_only"] && @broken == :sent_edit
    post
  end

  def delete(post)
    post["deleted"] = true
    copy(post)["deleted"] = true if @broken != :lost_delete
    post
  end

  def boost(post)
    boost = post.merge("id" => (@posts.size + 1).to_s, "uri" => "#{post['uri']}/boost", "text" => "", "boost" => true)
    @posts << boost
    request("away.test", "/inbox", "202", HOME_AGENT, boost["uri"]) if @broken == :sent_boost
    boost
  end

  def resolve(address)
    post = @posts.find { |one| one.values_at("uri", "url").include?(address) }
    return [] if @broken == :never_asked && post["local_only"]

    open = !post["local_only"] || @broken == :readable
    code = open ? "200" : { forbidden: "403" }.fetch(@broken, "404")
    request("home.test", URI(address).path, code, AWAY_AGENT)
    open && @broken != :unreadable ? [ { "content" => post["text"] } ] : []
  end

  def request(host, path, status, agent, body = "") = @log << { "host" => host, "path" => path, "status" => status, "agent" => agent, "body" => body }
end

RSpec.describe Federation::Checks do
  root = File.expand_path("../../..", __dir__)
  local = described_class::ALL.keys.grep(/local-only/)

  def results(broken = nil)
    servers = FakeServers.new(broken)
    people = %w[author viewer].to_h { |label| [ label, { "username" => "smoke_#{label}", "token" => label } ] }
    home, away = %i[home away].map do |name|
      client = StagingSmoke::Client.new("https://#{name}.test", transport: servers.method(name))
      described_class::Server.new(client: client, domain: "#{name}.test", accounts: { "accounts" => people })
    end
    time = 0
    described_class.new(home: home, away: away, state: servers.method(:state), log: -> { servers.log.dup }, sleeper: ->(seconds) { time += seconds }, clock: -> { time }).run
  end

  def failed(results) = results.select { |check| check["status"] == "failed" }.map { |check| check["id"] }

  it "passes when public posts arrive and local-only posts stay" do
    expect(results.map { |check| check["detail"] }).to all(eq(""))
    expect(failed(results)).to be_empty
  end

  {
    cut: /didn't arrive, so nothing here says/, cut_late: /"last" didn't arrive/, not_accepted: /follow request wasn't accepted/,
    no_sidekiq: /Sidekiq isn't running/, busy: /still had work to do/, retrying: /will try again later: 1 ActivityPub::DeliveryWorker/
  }.each do |problem, message|
    it "passes nothing with a broken connection (#{problem})" do
      expect(failed(results(problem))).to eq(described_class::ALL.keys)
      expect(results(problem).map { |check| check["detail"] }).to all(match(message))
    end
  end

  {
    sent: local - %w[fed-local-only-fetch], ignored: local, sent_unstored: local, sent_edit: %w[fed-local-only-edit], sent_boost: %w[fed-local-only-boost],
    lost_edit: %w[fed-edit], lost_delete: %w[fed-delete fed-local-only-redraft],
    readable: %w[fed-local-only-fetch], never_asked: %w[fed-local-only-fetch], forbidden: %w[fed-local-only-fetch], unreadable: %w[fed-fetch fed-local-only-fetch]
  }.each do |problem, ids|
    it "fails the right checks for #{problem}" do
      expect(failed(results(problem))).to match_array(ids)
    end
  end

  it "has each check in the feature list" do
    cases = Dir[File.join(root, "config/features/*.yml")].flat_map { |path| YAML.safe_load_file(path, permitted_classes: [ Date ])["scenarios"] }.flat_map { |scenario| scenario["cases"].to_a }
    expect(cases.select { |entry| entry["suite"] == "federation" }.map { |entry| entry["name"] }).to match_array(described_class::ALL.keys)
  end

  describe "the report" do
    around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }
    let(:out) { StringIO.new }

    it "says what failed, also in its exit status" do
      checks = results(:lost_edit)
      expect(Federation.report(checks, @dir, out, Time.now)).to eq(1)
      expect(JSON.parse(File.read(File.join(@dir, "federation.json")))).to include("verdict" => "failed", "checks" => checks)
      expect(File.read(File.join(@dir, "federation.md"))).to include("# Federation checks: failed", "still has the old text")
      expect(out.string).to include("::error::An edit of a public post arrives")
      expect(Federation.report(results, @dir, out, Time.now)).to eq(0)
    end

    it "needs the servers" do
      expect(Federation.run([ "--out", @dir ], out: out)).to eq(2)
      expect(Federation.run([ "--out", @dir, "--servers", File.join(@dir, "none.json") ], out: out)).to eq(2)
    end

    it "refuses a log that it can't read, except for a last line that is still being written" do
      path = File.join(@dir, "log")
      File.write(path, "{\"a\":1}\n{\"b\"")
      expect(Federation.requests(path)).to eq([ { "a" => 1 } ])
      File.write(path, "{\"a\"\n{}\n")
      expect { Federation.requests(path) }.to raise_error(described_class::Failed, /isn't JSON/)
    end
  end

  it "gives a server its own names only once Bundler has picked the gems" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "Gemfile"), "")
      # With its own lockfile: `bundle exec` hands down the one of the suite, which this would overwrite.
      env = { "FEDERATION_HOSTS" => "/names", "BUNDLE_GEMFILE" => File.join(dir, "Gemfile"), "BUNDLE_LOCKFILE" => File.join(dir, "Gemfile.lock"), "RUBYOPT" => "-r#{File.join(root, 'script/federation/resolve_names.rb')}" }
      code = 'puts Resolv::Hosts::DefaultFileName, $LOADED_FEATURES.grep(%r{/(?:bundler/setup|resolv|timeout)\.rb\z}).map { |path| File.basename(path, ".rb") }'
      expect(IO.popen(env, [ RbConfig.ruby, "-e", code ], chdir: dir, &:read).split).to eq(%w[/names setup timeout resolv])
      expect(File).to exist(File.join(dir, "Gemfile.lock"))
    end
  end

  describe "the rehearsal in CI" do
    steps = YAML.safe_load_file(File.join(root, ".github/workflows/staging-smoke.yml"), aliases: true).dig("jobs", "rehearse", "steps")

    # rehearse.sh itself is tested in rehearse_spec.rb.
    it "runs next to the other checks, and its result counts whatever they found" do
      runs = steps.map { |step| step["run"].to_s }
      start = runs.index { |run| run.include?("in_background.sh start") && run.include?("rehearse.sh") }
      wait = runs.index { |run| run.include?("in_background.sh wait") }
      others = %w[run_smoke_checks.rb run_api_checks.rb].map { |script| runs.rindex { |run| run.include?(script) } }
      # These look at the first server's Sidekiq and accounts, so nothing else may run then.
      after = [ "deployment_health.rb", 'smoke_accounts.rb" remove' ].map { |script| runs.index { |run| run.include?(script) } }

      expect([ start, *others, wait, *after ]).to eq([ start, *others, wait, *after ].sort)
      expect(steps[wait]["if"]).to eq("${{ !cancelled() && steps.federation.outcome == 'success' }}")
      expect(steps[start]).to include("id" => "federation")
      expect(steps.values_at(start, wait)).to all(satisfy { |step| !step.key?("continue-on-error") })
    end
  end
end
