# frozen_string_literal: true

# Runs all of Mastodon's own specs in several processes, from the host's
# directory, and keeps one RSpec JSON report per process:
#
#   ruby ../gem/script/ci/run_host_core.rb --dir DIR --processes 4
#
# --part 1/2 runs the first half of the files, for a job that shares the suite
# with another. The processes are numbered across the jobs, and workers.json
# lists all of them, with the other jobs' marked `elsewhere`, so the check
# notices a job whose results are missing.
#
# Mastodon leaves out its browser and streaming tests unless they are asked for.
# Run them afterwards, as process 5:
#
#   ruby ../gem/script/ci/run_host_core.rb --dir DIR --browser 5
#
# They need the built frontend and Playwright's Chromium, and use port 3000.
#
# This gem's own browser tests (spec/browser) run the same way, as process 5:
#
#   ruby ../gem/script/ci/run_host_core.rb --dir DIR --gem-browser 5
#
# Process N uses the database that TEST_ENV_NUMBER=N selects, and its own Redis
# database, so REDIS_URL must not be set (Mastodon prefers it). Writes
# DIR/workers.json and DIR/<N, browser or gem-browser>/{results.json,identity.json,exit-code,console.log}
# for script/ci/check_coverage.rb, which decides what the results mean.
#
# The processes share one folder for uploaded files, so the specs in ALONE run
# after the others, as the process "alone" with the first process's databases.
#
# Exit status: 0 when every process ran to the end, whatever its examples did,
# 1 otherwise, 2 for a wrong call.

require "fileutils"
require "json"
require "optparse"

module RunHostCore
  IDENTITY = File.expand_path("../upgrade/suite_identity.rb", __dir__)
  BROWSER = "browser"
  GEM_BROWSER = "gem-browser"
  GEM_TESTS = File.expand_path("../../spec/browser", __dir__)
  # Mastodon's spec/rails_helper.rb excludes these tags.
  BROWSER_TAGS = %w[js streaming].freeze
  BROWSER_TEST = /[\s,(](?::(?:#{BROWSER_TAGS.join('|')})\b|(?:#{BROWSER_TAGS.join('|')}): true)/
  # `tootctl media remove-orphans` deletes every uploaded file that isn't in its
  # own database, which includes those of the other processes.
  ALONE = %w[spec/lib/mastodon/cli/media_spec.rb].freeze

  module_function

  def run(argv, env: ENV, out: $stdout, command: %w[bundle exec rspec])
    options = { processes: 4 }
    OptionParser.new do |o|
      o.on("--dir DIR") { |value| options[:dir] = File.expand_path(value) }
      o.on("--processes N", Integer) { |value| options[:processes] = value }
      o.on("--part PART", %r{\A[1-9]\d*/[1-9]\d*\z}) { |value| options[:part] = value.split("/").map(&:to_i) }
      o.on("--browser N", Integer) { |value| options.merge!(browser: value, name: BROWSER) }
      o.on("--gem-browser N", Integer) { |value| options.merge!(browser: value, name: GEM_BROWSER) }
    end.parse!(argv)
    raise OptionParser::MissingArgument, "--dir" unless options[:dir]
    raise OptionParser::InvalidArgument, "--processes must be at least 1" unless options[:processes].positive?
    raise OptionParser::InvalidArgument, "--#{options[:name]} must be at least 1" unless options[:browser].nil? || options[:browser].positive?
    part, parts = options.fetch(:part, [ 1, 1 ])
    raise OptionParser::InvalidArgument, "--part #{part}/#{parts}" if part > parts || (options[:part] && options[:browser])
    raise OptionParser::InvalidArgument, "unset REDIS_URL: the processes would share one Redis database" unless env["REDIS_URL"].to_s.empty?

    files = Dir.glob(options[:name] == GEM_BROWSER ? "#{GEM_TESTS}/**/*_spec.rb" : "spec/**/*_spec.rb")
    files.select! { |file| File.read(file, encoding: "UTF-8").match?(BROWSER_TEST) } if options[:name] == BROWSER
    raise OptionParser::InvalidArgument, "no #{'browser ' if options[:browser]}spec files here" if files.empty?

    processes = options[:processes]
    alone = options[:browser].nil? && processes * parts > 1 ? files & ALONE : []
    plan =
      if options[:browser] then [ { "name" => options[:name], "number" => options[:browser].to_s, "files" => files.sort } ]
      else
        partition(files - alone, processes * parts).each_with_index.map do |group, index|
          { "name" => (index + 1).to_s, "number" => (index % processes + 1).to_s, "files" => group, "elsewhere" => (true if index / processes != part - 1) }.compact
        end
      end
    plan << { "name" => "alone", "number" => "1", "files" => alone, "elsewhere" => (true if part != 1) }.compact if alone.any?
    record(options[:dir], plan)
    workers = plan.reject { |worker| worker["elsewhere"] }
    together = workers.reject { |worker| worker["name"] == "alone" }
    codes = [ together, workers - together ].flat_map do |group|
      group.map { |worker| start(worker, options[:dir], command) }.map { |dir, pid| finish(dir, pid) }
    end
    workers.zip(codes) { |worker, code| out.puts "Process #{worker['name']}: #{worker['files'].size} files, exit status #{code}" }
    codes.all? { |code| [ 0, 1 ].include?(code) } ? 0 : 1
  rescue OptionParser::ParseError => e
    out.puts "::error::#{e.message}"
    2
  end

  # Keeps the processes of an earlier call, so that the check sees all of them.
  def record(dir, workers)
    FileUtils.mkdir_p(dir)
    path = File.join(dir, "workers.json")
    names = workers.map { |worker| worker["name"] }
    earlier = File.file?(path) ? JSON.parse(File.read(path)).reject { |worker| names.include?(worker["name"]) } : []
    File.write(path, JSON.pretty_generate(earlier + workers))
  end

  # Largest files first, each to the group with the least so far.
  def partition(files, count)
    groups = Array.new([ count, files.size ].min) { { size: 0, files: [] } }
    files.sort_by { |file| [ -File.size(file), file ] }.each do |file|
      group = groups.min_by { |g| g[:size] }
      group[:files] << file
      group[:size] += File.size(file)
    end
    groups.map { |group| group[:files].sort }
  end

  def start(worker, dir, command)
    target = File.join(dir, worker["name"])
    FileUtils.mkdir_p(target)
    env = { "TEST_ENV_NUMBER" => worker["number"], "NEWSMAST_SPEC_IDENTITY_PATH" => File.join(target, "identity.json") }
    tags = [ BROWSER, GEM_BROWSER ].include?(worker["name"]) ? BROWSER_TAGS.flat_map { |tag| [ "--tag", tag ] } : []
    pid = Process.spawn(env, *command, *tags, "--require", IDENTITY, "--format", "progress",
                        "--format", "json", "--out", File.join(target, "results.json"), *worker["files"],
                        in: File::NULL, %i[out err] => File.join(target, "console.log"))
    [ target, pid ]
  end

  def finish(target, pid)
    _pid, status = Process.wait2(pid)
    code = status.exitstatus || (128 + status.termsig.to_i)
    File.write(File.join(target, "exit-code"), code.to_s)
    code
  end
end

exit RunHostCore.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
