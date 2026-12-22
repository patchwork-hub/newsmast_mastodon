# frozen_string_literal: true

# Runs all of Mastodon's own specs in several processes, from the host's
# directory, and keeps one RSpec JSON report per process:
#
#   ruby ../gem/script/ci/run_host_core.rb --dir DIR --processes 4
#
# Process N uses the database that TEST_ENV_NUMBER=N selects, and its own Redis
# database, so REDIS_URL must not be set (Mastodon prefers it). Writes
# DIR/workers.json and DIR/<N>/{results.json,identity.json,exit-code,console.log}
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
  # `tootctl media remove-orphans` deletes every uploaded file that isn't in its
  # own database, which includes those of the other processes.
  ALONE = %w[spec/lib/mastodon/cli/media_spec.rb].freeze

  module_function

  def run(argv, env: ENV, out: $stdout, command: %w[bundle exec rspec])
    options = { processes: 4 }
    OptionParser.new do |o|
      o.on("--dir DIR") { |value| options[:dir] = File.expand_path(value) }
      o.on("--processes N", Integer) { |value| options[:processes] = value }
    end.parse!(argv)
    raise OptionParser::MissingArgument, "--dir" unless options[:dir]
    raise OptionParser::InvalidArgument, "--processes must be at least 1" unless options[:processes].positive?
    raise OptionParser::InvalidArgument, "unset REDIS_URL: the processes would share one Redis database" unless env["REDIS_URL"].to_s.empty?

    files = Dir.glob("spec/**/*_spec.rb")
    raise OptionParser::InvalidArgument, "no spec files here" if files.empty?

    alone = options[:processes] > 1 ? files & ALONE : []
    workers = partition(files - alone, options[:processes]).each.with_index(1).map { |group, number| { "name" => number.to_s, "files" => group } }
    together = workers.dup
    workers << { "name" => "alone", "files" => alone } if alone.any?
    FileUtils.mkdir_p(options[:dir])
    File.write(File.join(options[:dir], "workers.json"), JSON.pretty_generate(workers))
    codes = [ together, workers - together ].flat_map do |group|
      group.map { |worker| start(worker, options[:dir], command) }.map { |dir, pid| finish(dir, pid) }
    end
    workers.zip(codes) { |worker, code| out.puts "Process #{worker['name']}: #{worker['files'].size} files, exit status #{code}" }
    codes.all? { |code| [ 0, 1 ].include?(code) } ? 0 : 1
  rescue OptionParser::ParseError => e
    out.puts "::error::#{e.message}"
    2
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
    number = worker["name"] == "alone" ? "1" : worker["name"]
    env = { "TEST_ENV_NUMBER" => number, "NEWSMAST_SPEC_IDENTITY_PATH" => File.join(target, "identity.json") }
    pid = Process.spawn(env, *command, "--require", IDENTITY, "--format", "progress",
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
