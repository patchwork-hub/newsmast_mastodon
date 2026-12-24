# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"
require "yaml"
require_relative "../../../script/staging/run_api_checks"

# A Mastodon in memory that knows a few of the requests and answers 404 to the
# rest, as a real one does for a feature that is turned off. `broken` makes it
# misbehave in one way. .github/workflows/staging-smoke.yml runs the checks on a
# real host.
class FakeApiHost
  attr_reader :requests

  def initialize(accounts, broken: nil)
    @tokens = accounts["accounts"].values.map { |person| "Bearer #{person['token']}" }
    @broken = broken
    @requests = []
    @choices = { "email" => false, "alttext" => false }
  end

  def call(verb, path, headers, body)
    @requests << [ verb, path, headers, body ]
    data = body ? JSON.parse(body) : {}
    code, answer = route(verb, path, data, headers, @tokens.include?(headers["Authorization"]))
    StagingSmoke::Response.new(code: code, headers: { "set-cookie" => [] }, body: answer.is_a?(String) ? answer : JSON.generate(answer))
  end

  private

  def route(verb, path, data, headers, known)
    case [ verb, path ]
    in [ "GET", "/api/v2/instance" ] then [ 200, { "version" => "4.7.7", "domain" => "localhost:3000" } ]
    in [ "POST", "/api/v1/ghost_webhooks" ] then ghost(data, headers)
    in [ "POST", "/api/v1/wordpress_webhooks" ] then data["auth_token"] == "wordpress" ? [ 200, { "message" => "Webhook received" } ] : [ 401, {} ]
    in [ _, _ ] if !known && @broken != :open then [ path.match?(%r{/v1/(?:notification_tokens|user_locales|channels|local_only_posts)}) ? 422 : 401, {} ]
    in [ "GET", %r{/(email|alttext)_settings\z} ] then [ 200, { "data" => @choices[Regexp.last_match(1)] } ]
    in [ "POST", %r{/(email|alttext)_settings/} ] then choose(Regexp.last_match(1), data.values.first)
    in [ "GET", "/api/v1/local_only_posts/getLocalOnlySetting" ] then setting
    in [ _, _ ] then [ 404, { "error" => "Record not found" } ]
    end
  end

  # Answers with the new choice even when it isn't stored.
  def choose(name, choice)
    @choices[name] = choice unless @broken == :not_stored && name == "email"
    [ 200, { "data" => choice } ]
  end

  def setting
    case @broken
    when :no_json then [ 200, "<html>" ]
    when :accepted then [ 202, { "local_only" => false } ]
    else [ 200, { "local_only" => false } ]
    end
  end

  def ghost(data, headers)
    time = headers["X-Ghost-Signature"].to_s[/t=(\d+)/, 1]
    signature = OpenSSL::HMAC.hexdigest("SHA256", "ghost", "#{JSON.generate(data)}#{time}")
    valid = headers["X-Ghost-Signature"].to_s.include?(signature) || (@broken == :any_signature && time)
    valid ? [ 200, { "message" => "Webhook received" } ] : [ 401, {} ]
  end
end

RSpec.describe StagingSmoke::ApiChecks do
  around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

  root = File.expand_path("../../..", __dir__)
  let(:out) { StringIO.new }
  let(:settings) { { "GHOST_WEBHOOK_SECRET" => "ghost", "WP_WEBHOOK_TOKEN" => "wordpress", "COMMUNITY_HMAC_SECRET" => "members", "VIDEO_LOCAL_TIMELINE_URL_PREFIXES" => "https://video.invalid" } }
  let(:accounts) do
    people = %w[author viewer admin member].to_h { |label| [ label, { "id" => label, "username" => "smoke_#{label}", "email" => "#{label}@example.com", "password" => "password-of-#{label}", "token" => "token-of-#{label}" } ] }
    { "domain" => "localhost:3000", "client_id" => "client", "client_secret" => "secret-of-client", "accounts" => people }
  end
  let(:deployment) { { "environment" => "rehearsal", "url" => "http://localhost:3000", "mastodon_version" => "4.7.7" } }
  let(:revision) { { "schema_version" => 1, "local_domain" => "localhost:3000", "web_domain" => "localhost:3000", "mastodon_version" => "4.7.7", "gem_version" => "4.7.7.0", "files_installed" => true, "pending_migrations" => 0, "features" => {} } }
  # What the fake host knows. The rest is turned off there.
  let(:known) { %w[api-mail-choice api-alttext api-local-only-setting api-webhooks api-visitors] }

  def run_checks(broken: nil, deployment: self.deployment, accounts: self.accounts, settings: self.settings)
    @host = FakeApiHost.new(accounts, broken: broken)
    files = { "deployment" => deployment, "revision" => revision, "accounts" => accounts }.flat_map do |name, data|
      File.write(File.join(@dir, "#{name}.json"), JSON.generate(data))
      [ "--#{name}", File.join(@dir, "#{name}.json") ]
    end
    stub_const("ENV", ENV.to_h.except(*described_class::SETTINGS).merge(settings))
    client = StagingSmoke::Client.new("http://localhost:3000", transport: @host.method(:call))
    StagingSmoke.run([ *files, "--out", File.join(@dir, "out") ], out: out, client: client, sleeper: ->(_) { raise "nothing to wait for" }, suite: StagingSmoke::API)
  end

  def report = JSON.parse(File.read(File.join(@dir, "out/api.json")))
  def passed = report["checks"].select { |check| check["status"] == "passed" }.map { |check| check["id"] }
  def detail(id) = report["checks"].find { |check| check["id"] == id }["detail"]

  it "sends every request of the collection, or says why not" do
    names = ->(items) { items.flat_map { |item| item["item"] ? names.call(item["item"]) : [ item["name"] ] } }
    collection = names.call(JSON.parse(File.read(File.join(root, "docs/newsmast-api.postman_collection.json")))["item"])

    expect(described_class::REQUESTS.values.flatten + described_class::NOT_SENT.keys).to match_array(collection)
    expect(described_class::NOT_SENT.values).to all(match(/\w.*\.\z/))
  end

  it "has each check in the feature list" do
    cases = Dir[File.join(root, "config/features/*.yml")].flat_map { |path| YAML.safe_load_file(path, permitted_classes: [ Date ])["scenarios"] }.flat_map { |scenario| scenario["cases"].to_a }
    expect(cases.select { |entry| entry["suite"] == "live_api" }.map { |entry| entry["name"] }.uniq).to match_array(described_class::ALL.map(&:id))
  end

  it "passes only what the host really answers, and fails what is turned off" do
    expect(run_checks).to eq(1)

    expect(passed).to match_array(known)
    expect(report["checks"].map { |check| check["status"] }.uniq).to match_array(%w[passed failed])
    expect(detail("api-video-feed")).not_to be_empty
    expect(report).to include("kind" => "rehearsal", "verdict" => "failed", "manual" => [])
    expect(File.read(File.join(@dir, "out/api.md"))).to start_with("# Live API checks: failed").and(satisfy { |text| !text.include?("by hand") })
  end

  {
    not_stored: [ "api-mail-choice", /the stored choice: got false, expected true/ ],
    any_signature: [ "api-webhooks", /ghost_webhooks answered 200, not 401/ ],
    accepted: [ "api-local-only-setting", /answered 202, not 200/ ],
    no_json: [ "api-local-only-setting", /didn't answer with JSON/ ],
    open: [ "api-visitors", %r{GET /api/v1/patchwork/email_settings answered 200, not 401} ]
  }.each do |problem, (id, message)|
    it "fails #{id} for #{problem}" do
      expect(run_checks(broken: problem)).to eq(1)
      expect(known - passed).to eq([ id ])
      expect(detail(id)).to match(message)
    end
  end

  it "fails a check that never got a successful answer to one of its requests" do
    allow_any_instance_of(described_class).to receive(:check_api_alttext).and_return(nil)
    run_checks
    expect(detail("api-alttext")).to eq("never answered with success: #{described_class::REQUESTS['api-alttext'].join(', ')}")
  end

  it "refuses anything but a rehearsal, without contacting the host" do
    staging = { "environment" => "staging", "url" => "https://staging.example.com", "mastodon_version" => "4.7.7", "gem_tag" => "v4.7.7.1", "host_revision" => "c" * 40, "approved_by" => "@operator", "approved_at" => "2026-12-16T10:00:00Z" }
    expect(run_checks(deployment: staging)).to eq(2)
    expect(run_checks(deployment: deployment.merge("url" => "https://staging.example.com"))).to eq(2)
    expect(@host.requests).to be_empty
    expect(out.string).to include("only run in a rehearsal on this machine", "a rehearsal only runs against this machine")
  end

  it "says which setting or account is missing" do
    expect(run_checks(settings: settings.except("WP_WEBHOOK_TOKEN"))).to eq(2)
    expect(run_checks(accounts: accounts.merge("accounts" => accounts["accounts"].except("member")))).to eq(2)
    expect(out.string).to include("Set WP_WEBHOOK_TOKEN to the values of the host", "live-api")
  end

  it "runs in the rehearsal, also after a failed smoke check, with what it needs turned on" do
    job = YAML.safe_load_file(File.join(root, ".github/workflows/staging-smoke.yml"), aliases: true).dig("jobs", "rehearse")
    step = job["steps"].find { |entry| entry["run"].to_s.include?("run_api_checks.rb") }

    expect(job["env"].keys).to include(*described_class::SETTINGS, "VIDEO_LOCAL_TIMELINE_ENABLED", "CAMFED_OAUTH_APP_ID")
    expect(step["if"]).to include("!cancelled()")
    expect(step).not_to include("continue-on-error")
    expect(job["steps"].map { |entry| entry["run"].to_s }.join).to include("live-api")
  end
end
