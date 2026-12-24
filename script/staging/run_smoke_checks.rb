# frozen_string_literal: true

# Checks a staging deployment: first that the host runs the approved Mastodon
# and newsmast_mastodon, then, only if it does, sign-in, posts, drafts,
# feeds, search and admin access with synthetic accounts.
#
#   ruby script/staging/run_smoke_checks.rb --deployment deployment.json \
#     --revision revision.json --accounts accounts.json --out DIR
#
# See docs/internal/mastodon-upgrade/staging-checks.md for the files. It
# deploys nothing, approves nothing and refuses any environment but staging.
# DIR/smoke.json and DIR/smoke.md hold no password, token or client secret.
#
# Exit status: 0 every applicable check passed, 1 one failed or the
# deployment doesn't match, 2 invalid call or files. Standard library only.

require "fileutils"
require "json"
require "optparse"
require "time"
require_relative "deployment"
require_relative "smoke_checks"
require_relative "smoke_client"

module StagingSmoke
  # What stays with the operator: it needs another server, a mail box, an
  # identity provider, a phone, or eyes.
  MANUAL = [
    "Sign-in with two-factor authentication, and through LDAP, PAM or SSO where this host uses them",
    "Registration, email confirmation and password reset, with the mails they send",
    "Federation both ways: follow, post, reply, boost and edit with a test account on another server",
    "A local-only post isn't visible on that other server",
    "Keyword filters hide a matching post and account",
    "Channel sign-in and channel feeds, where this host has them",
    "Push notifications and deep links in the mobile apps",
    "The composer in a browser: post, media upload, the federation choice and its texts",
    "One check per upstream security fix of this release"
  ].freeze

  # What a run checks, and the name of its report.
  Suite = Struct.new(:checks, :name, :title, :manual, :rehearsal_only, keyword_init: true)
  SMOKE = Suite.new(checks: Checks, name: "smoke", title: "Smoke checks", manual: MANUAL)

  module_function

  def run(argv, out: $stdout, client: nil, sleeper: method(:sleep), now: Time.now, suite: SMOKE)
    options = parse(argv)
    deployment = Deployment.new(read(options[:deployment]))
    raise Error, "The #{suite.title} only run in a rehearsal on this machine" if suite.rehearsal_only && !deployment.rehearsal?

    revision = read(options[:revision])
    accounts = accounts(read(options[:accounts]))
    client ||= Client.new(deployment.url, proxied: deployment.rehearsal?)
    objects = deployment.rehearsal? ? [] : tag_objects(options[:gem_root], deployment.data["gem_tag"])

    instance = instance(client)
    mismatches = deployment.mismatches(revision, instance, tag_objects: objects, now: now)
    mismatches << "The accounts were made on #{accounts['domain']}, not here" if mismatches.empty? && accounts["domain"] != revision["local_domain"]
    notices = []
    checks =
      if mismatches.empty?
        smoke = suite.checks.new(client, accounts.merge(accounts["accounts"]), revision, rehearsal: deployment.rehearsal?, sleeper: sleeper)
        smoke.run.tap { notices = smoke.notices }
      else
        suite.checks::ALL.map { |check| { "id" => check.id, "title" => check.title, "status" => "blocked", "detail" => "the deployment doesn't match" } }
      end

    report = report(deployment, revision, mismatches, checks, notices, now, suite)
    write(options[:out], report, secrets(accounts), suite)
    summarize(report, out, secrets(accounts), suite)
    report["verdict"] == "passed" ? 0 : 1
  rescue OptionParser::ParseError, Error, JSON::ParserError, SystemCallError => e
    out.puts e.message.lines.map { |line| "::error::#{line.chomp}" }
    2
  end

  def parse(argv)
    options = { gem_root: File.expand_path("../..", __dir__) }
    OptionParser.new do |o|
      o.on("--deployment PATH") { |v| options[:deployment] = v }
      o.on("--revision PATH") { |v| options[:revision] = v }
      o.on("--accounts PATH") { |v| options[:accounts] = v }
      o.on("--out DIR") { |v| options[:out] = v }
      o.on("--gem-root DIR") { |v| options[:gem_root] = v }
    end.parse!(argv)
    missing = %i[deployment revision accounts out].reject { |key| options[key] }
    raise OptionParser::MissingArgument, missing.map { |key| "--#{key}" }.join(", ") if missing.any?

    options
  end

  def read(path)
    JSON.parse(File.read(path, encoding: "UTF-8"))
  rescue JSON::ParserError
    # Without the parser's message: it quotes the file, which may hold secrets.
    raise Error, "#{path} is not valid JSON"
  end

  def accounts(data)
    people = data.is_a?(Hash) ? data["accounts"] : nil
    valid = people.is_a?(Hash) && %w[domain client_id client_secret].all? { |key| data[key].is_a?(String) } && %w[author viewer admin].all? do |label|
      person = people[label]
      person.is_a?(Hash) && %w[id username email password token].all? { |key| person[key].is_a?(String) } && person["username"].start_with?("smoke_")
    end
    raise Error, "The accounts file must come from smoke_accounts.rb" unless valid

    data
  end

  # The instance, or why there is none.
  def instance(client)
    response = client.get("/api/v2/instance")
    response.code == 200 ? response.json : "HTTP #{response.code}"
  rescue StandardError => e
    e.message
  end

  def secrets(accounts)
    [ accounts["client_secret"], *accounts["accounts"].values.flat_map { |person| person.values_at("password", "token") } ].compact
  end

  def report(deployment, revision, mismatches, checks, notices, now, suite)
    passed = mismatches.empty? && checks.all? { |check| %w[passed not_applicable].include?(check["status"]) }
    {
      "schema_version" => 1,
      "kind" => deployment.rehearsal? ? "rehearsal" : "staging",
      "verdict" => passed ? "passed" : "failed",
      "checked_at" => now.utc.iso8601,
      "deployment" => deployment.data.slice(*Deployment::FIELDS),
      "revision" => revision,
      "mismatches" => mismatches,
      "checks" => checks,
      "manual" => suite.manual,
      "notices" => notices
    }
  end

  def write(dir, report, secrets, suite)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "#{suite.name}.json"), redact("#{JSON.pretty_generate(report)}\n", secrets))
    File.write(File.join(dir, "#{suite.name}.md"), redact(markdown(report, suite), secrets))
  end

  def redact(text, secrets) = secrets.reduce(text) { |result, secret| result.gsub(secret, "[REDACTED]") }

  def markdown(report, suite)
    deployment = report["deployment"]
    cell = ->(text) { text.to_s.gsub(/[\\|]/) { |character| "\\#{character}" }.gsub(/\s+/, " ") }
    lines = [ "# #{suite.title}: #{report['verdict']}", "" ]
    lines.push("This was a rehearsal on a local host, not a staging result.", "") if report["kind"] == "rehearsal"
    lines << "- Host: #{deployment['url']}"
    lines << "- Expected: Mastodon #{deployment['mastodon_version']}, newsmast_mastodon #{deployment['gem_tag'] || 'from a checkout'}"
    lines << "- Deployment approved by #{deployment['approved_by']} at #{deployment['approved_at']}" if deployment["approved_by"]
    lines << "- Checked at #{report['checked_at']}"
    lines.push("", "## The deployment doesn't match", "", *report["mismatches"].map { |text| "- #{text}" }) if report["mismatches"].any?
    lines.push("", "## Checks", "", "| Check | Result | Detail |", "| --- | --- | --- |")
    lines.concat(report["checks"].map { |check| "| #{cell.call(check['title'])} | #{check['status'].tr('_', ' ')} | #{cell.call(check['detail'])} |" })
    lines.push("", "## Still to check by hand", "", *report["manual"].map { |text| "- [ ] #{text}" }) if report["manual"].any?
    lines.push("", "## Notices", "", *report["notices"].map { |text| "- #{text}" }) if report["notices"].any?
    "#{lines.join("\n")}\n"
  end

  def summarize(report, out, secrets, suite)
    lines = report["mismatches"].map { |text| "::error::#{text}" }
    report["checks"].each do |check|
      lines << "#{check['status'].tr('_', ' ').ljust(14)} #{check['title']}#{": #{check['detail']}" unless check['detail'].empty?}"
      lines << "::error::#{check['title']}: #{check['detail']}" if check["status"] == "failed"
    end
    lines.concat(report["notices"].map { |text| "::warning::#{text}" })
    lines << "#{suite.title} #{report['verdict']}.#{" #{report['manual'].size} checks remain to be done by hand." if report['manual'].any?}"
    out.puts redact(lines.join("\n"), secrets)
  end
end

exit StagingSmoke.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
