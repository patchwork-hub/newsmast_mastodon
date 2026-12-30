# frozen_string_literal: true

# Checks what a Mastodon with this gem sends to another server, and what it
# keeps, with the two servers that servers.sh started on this machine:
#
#   ruby script/federation/run_federation_checks.rb --servers DIR/servers.json --out OUT [--wait SECONDS]
#
# --wait is how long a post may take to arrive (60 seconds). Writes
# OUT/federation.json and OUT/federation.md, without passwords or tokens.
#
# Exit status: 0 every check passed, 1 one failed, 2 invalid call or files.
# Standard library only.

require "fileutils"
require "json"
require "net/http"
require "optparse"
require "tempfile"
require "time"
require_relative "federation_checks"

module Federation
  STATE = File.expand_path("server_state.rb", __dir__)

  module_function

  def run(argv, out: $stdout, now: Time.now)
    options = { wait: 60 }
    OptionParser.new do |o|
      o.on("--servers PATH") { |value| options[:servers] = value }
      o.on("--out DIR") { |value| options[:out] = value }
      o.on("--wait SECONDS", Integer) { |value| options[:wait] = value }
    end.parse!(argv)
    missing = %i[servers out].reject { |key| options[key] }
    raise OptionParser::MissingArgument, missing.map { |key| "--#{key}" }.join(", ") if missing.any?

    setup = JSON.parse(File.read(options[:servers]))
    servers = %w[home away].to_h { |name| [ name.to_sym, server(setup.fetch(name), setup.fetch("certificate"), setup.fetch("address")) ] }
    state = ->(name) { state(setup.fetch(name.to_s).fetch("run"), servers[:home]) }
    checks = Checks.new(**servers, state: state, log: -> { requests(setup.fetch("log")) }, wait: options[:wait]).run
    report(checks, options[:out], out, now)
  rescue OptionParser::ParseError, JSON::ParserError, KeyError, SystemCallError => e
    out.puts "::error::#{e.class}: #{e.message.lines.first.to_s.chomp[0, 200]}"
    2
  end

  def server(entry, certificate, address)
    accounts = JSON.parse(File.read(entry.fetch("accounts")))
    url = URI(entry.fetch("url"))
    Checks::Server.new(client: StagingSmoke::Client.new(url.to_s, transport: transport(url, certificate, address)), domain: url.host, accounts: accounts)
  end

  # Always to this machine, whatever the name would resolve to.
  def transport(url, certificate, address)
    lambda do |verb, path, headers, body|
      http = Net::HTTP.new(url.host, url.port, nil)
      http.ipaddr = address
      http.use_ssl = true
      http.ca_file = certificate
      http.open_timeout = http.read_timeout = StagingSmoke::Client::TIMEOUT
      response = http.send_request(verb, path, body, headers)
      StagingSmoke::Response.new(code: response.code.to_i, headers: {}, body: response.body.to_s.dup.force_encoding("UTF-8"))
    end
  end

  def state(command, home)
    Tempfile.create([ "state", ".json" ]) do |file|
      log = IO.popen([ command, "bin/rails", "runner", STATE, file.path, home.accounts.dig("accounts", "author", "username"), home.domain ], err: %i[child out], &:read)
      raise Checks::Failed, "server_state.rb failed: #{log.lines.last(3).join(' ')[0, 300]}" unless $?.success?

      JSON.parse(File.read(file.path))
    end
  end

  # The last line may still be incomplete.
  def requests(path)
    File.readlines(path, encoding: "UTF-8").filter_map do |line|
      JSON.parse(line.scrub)
    rescue JSON::ParserError
      raise Checks::Failed, "the proxy's log has a line that isn't JSON" if line.end_with?("\n")
    end
  end

  def report(checks, dir, out, now)
    verdict = checks.all? { |check| check["status"] == "passed" } ? "passed" : "failed"
    FileUtils.mkdir_p(dir)
    data = { "schema_version" => 1, "kind" => "federation", "verdict" => verdict, "checked_at" => now.utc.iso8601, "checks" => checks }
    File.write(File.join(dir, "federation.json"), "#{JSON.pretty_generate(data)}\n")
    rows = checks.map { |check| "| #{check['title']} | #{check['status']} | #{check['detail'].gsub(/[\\|]/) { |character| "\\#{character}" }.gsub(/\s+/, ' ')} |" }
    File.write(File.join(dir, "federation.md"), [ "# Federation checks: #{verdict}", "", "| Check | Result | Detail |", "| --- | --- | --- |", *rows, "" ].join("\n"))
    checks.each do |check|
      out.puts "#{check['status'].ljust(8)} #{check['title']}"
      out.puts "::error::#{check['title']}: #{check['detail'].gsub(/\s+/, ' ')}" if check["status"] == "failed"
    end
    out.puts "Federation checks #{verdict}."
    verdict == "passed" ? 0 : 1
  end
end

exit Federation.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
