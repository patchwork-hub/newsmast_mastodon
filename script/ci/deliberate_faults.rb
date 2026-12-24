# frozen_string_literal: true

# Checks that the tests of critical features notice when these break. It makes
# one deliberate mistake of config/deliberate_faults.yml at a time in a checkout
# of the gem, runs the tests that have to notice it in Mastodon, and undoes it.
#
#   ruby script/ci/deliberate_faults.rb --gem DIR --out DIR [--only ID] [--timeout SECONDS]
#
# DIR is a checkout that nobody works in and that the host's Gemfile points to.
# RSpec runs there with the environment that this script gets: BUNDLE_GEMFILE,
# MASTODON_ROOT and the services, as in .github/workflows/deliberate-faults.yml.
#
# A fault is
#   detected   every named test failed on an expectation
#   survived   a named test passed
#   timeout    the tests didn't finish
#   error      a named test didn't run, or stopped for another reason
# Exit status: 0 all detected, 1 one survived, 2 invalid invocation or list, 3
# blocked: a time-out or an error, which says nothing about the tests.
#
# Standard library only.

require "date"
require "fileutils"
require "json"
require "open3"
require "optparse"
require "prism"
require "yaml"

module DeliberateFaults
  LIST = "config/deliberate_faults.yml"
  KEYS = %w[id change file from to cases].freeze
  SUITES = %w[standalone_spec host_spec host_request].freeze
  # Copied into Mastodon by the installer.
  INSTALLED = %r{\Aapp/(?:chewy|javascript|views)/}
  EXPECTATIONS = %w[
    RSpec::Expectations::ExpectationNotMetError RSpec::Expectations::MultipleExpectationsNotMetError RSpec::Mocks::MockExpectationError
  ].freeze
  STATUSES = %w[detected survived timeout error].freeze
  EXIT = { "passed" => 0, "failed" => 1, "blocked" => 3 }.freeze

  class Error < StandardError; end

  # results: RSpec's parsed JSON report, or nil.
  Run = Struct.new(:timed_out, :results)
  Verdict = Struct.new(:status, :details)

  module_function

  def load(root) = YAML.safe_load_file(File.join(root, LIST)).fetch("faults")

  # { id => case } for the cases that run as RSpec in Mastodon. The whole suite
  # does, also what counts as evidence of the standalone one.
  def cases(root)
    Dir.glob(File.join(root, "config/features/*.yml")).flat_map { |path| YAML.safe_load_file(path, permitted_classes: [ Date ])["scenarios"].to_a }
       .flat_map { |scenario| scenario["cases"].to_a }.select { |entry| SUITES.include?(entry["suite"]) }.to_h { |entry| [ entry["id"], entry ] }
  end

  def problems(faults, root)
    known = cases(root)
    repeated = faults.map { |fault| fault["id"] }.tally.select { |_, count| count > 1 }.keys.map { |id| "#{id}: it is there more than once" }
    repeated + faults.flat_map { |fault| fault_problems(fault, known, root).map { |problem| "#{fault['id']}: #{problem}" } }
  end

  def fault_problems(fault, known, root)
    return [ "it needs #{KEYS.join(', ')} and nothing else" ] unless fault.compact.keys.sort == KEYS.sort

    unknown = fault["cases"] - known.keys
    found = unknown.map { |id| "#{id} is not a registered case that runs in Mastodon's RSpec" }
    found << "it names no case" if fault["cases"].empty?
    found + change_problems(fault, root)
  end

  def change_problems(fault, root)
    file, from, to = fault.values_at("file", "from", "to")
    return [ "#{file} is copied into Mastodon, so changing it here has no effect" ] if file.match?(INSTALLED)
    return [ "#{file} is not a Ruby file under app or lib" ] unless file.match?(%r{\A(?:app|lib)/.*\.rb\z}) && File.file?(File.join(root, file))
    return [ "it changes nothing" ] if from == to

    source = File.read(File.join(root, file), encoding: "UTF-8")
    count = source.scan(from).size
    return [ "#{file} has its `from` #{count} times instead of once" ] unless count == 1

    Prism.parse_success?(source.sub(from) { to }) ? [] : [ "#{file} doesn't parse with it" ]
  end

  def judge(cases, run)
    return Verdict.new("timeout", [ "the tests did not finish" ]) if run.timed_out
    return Verdict.new("error", [ "RSpec left no results" ]) unless run.results.is_a?(Hash)
    return Verdict.new("error", [ "RSpec could not load the tests" ]) if run.results.dig("summary", "errors_outside_of_examples_count").to_i.positive?

    found = run.results["examples"].to_h { |example| [ [ example["file_path"].delete_prefix("./"), example["full_description"] ], example ] }
    errors = cases.filter_map { |entry| error_of(entry, found[entry.values_at("file", "name")]) }
    return Verdict.new("error", errors) if errors.any?

    passed = cases.select { |entry| found[entry.values_at("file", "name")]["status"] == "passed" }
    Verdict.new(passed.empty? ? "detected" : "survived", passed.map { |entry| "#{entry['id']} passed: #{entry['name']}" })
  end

  # Why a test says nothing about the fault, or nil.
  def error_of(entry, example)
    status = example ? example["status"] : "missing"
    return "#{entry['id']} did not run (#{status})" unless %w[passed failed].include?(status)

    exception = example["exception"]
    return if status == "passed" || EXPECTATIONS.include?(exception["class"])

    "#{entry['id']} stopped with #{exception['class']}: #{exception['message'].to_s.strip.lines.first.to_s.strip}"
  end

  def run(argv, out: $stdout, runner: nil)
    options = parse(argv)
    root = options.fetch(:gem)
    faults = load(root)
    found = problems(faults, root)
    raise Error, found.join("\n") if found.any?

    if options[:only]
      faults = faults.select { |fault| fault["id"] == options[:only] }
      raise Error, "There is no fault #{options[:only]}" if faults.empty?
    end
    refuse_changes(faults, root)

    FileUtils.mkdir_p(options.fetch(:out))
    runner ||= ->(cases, name) { rspec(cases, name, options) }
    check(faults, root, options.fetch(:out), out, runner)
  rescue OptionParser::ParseError, Error, KeyError, Errno::ENOENT, Psych::Exception => e
    out.puts "::error::#{e.message}"
    2
  end

  def parse(argv)
    options = { timeout: 300.0 }
    OptionParser.new do |o|
      o.on("--gem DIR") { |value| options[:gem] = File.expand_path(value) }
      o.on("--out DIR") { |value| options[:out] = File.expand_path(value) }
      o.on("--only ID") { |value| options[:only] = value }
      o.on("--timeout SECONDS", Float) { |value| options[:timeout] = value }
    end.parse!(argv.dup)
    %i[gem out].each { |name| raise OptionParser::MissingArgument, "--#{name}" unless options[name] }
    options
  end

  # The file is written back afterwards, and so would be somebody's work.
  def refuse_changes(faults, root)
    changed, status = Open3.capture2("git", "-C", root, "status", "--porcelain", "--", *faults.map { |fault| fault["file"] }.uniq)
    raise Error, "#{root} is not a Git checkout" unless status.success?
    raise Error, changed.lines.map { |line| "#{line[3..].strip} has changes that aren't committed" }.join("\n") unless changed.empty?
  end

  def check(faults, root, dir, out, runner)
    known = cases(root)
    all = faults.flat_map { |fault| fault["cases"] }.uniq.map { |id| known.fetch(id) }
    problem = healthy(all, runner.call(all, "before")) { |details| "The tests don't pass without a fault: #{details}" }
    results = problem ? [] : faults.map { |fault| try(fault, root, known, out, runner) }
    problem ||= healthy(all, runner.call(all, "after")) { |details| "The tests don't pass anymore after the last fault, so its results may be wrong: #{details}" }
    report(results, problem, dir, out)
  end

  # Without a fault every test has to pass. The problem, or nil.
  def healthy(cases, run)
    verdict = judge(cases, run)
    failed = cases.map { |entry| "#{entry['id']} passed: #{entry['name']}" } - verdict.details
    return if verdict.status == "survived" && failed.empty?

    yield(verdict.status == "survived" || verdict.status == "detected" ? failed.map { |line| line[/\A\S+/] }.join(", ") : verdict.details.join("; "))
  end

  def try(fault, root, known, out, runner)
    path = File.join(root, fault["file"])
    source = File.binread(path)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    verdict = begin
      File.binwrite(path, source.dup.force_encoding("UTF-8").sub(fault["from"]) { fault["to"] })
      tests = fault["cases"].map { |id| known.fetch(id) }
      judge(tests, runner.call(tests, fault["id"]))
    ensure
      File.binwrite(path, source)
    end
    out.puts "#{'::error::' unless verdict.status == 'detected'}#{[ "#{fault['id']} #{verdict.status}", *verdict.details.first(3) ].join(': ')}"
    fault.slice("id", "change", "file", "cases").merge("status" => verdict.status, "details" => verdict.details,
                                                       "seconds" => (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1))
  end

  def rspec(cases, name, options)
    results = File.join(options[:out], "#{name}.json")
    FileUtils.rm_f(results)
    command = [ "bundle", "exec", "rspec", *cases.map { |entry| entry["file"] }.uniq, *cases.flat_map { |entry| [ "--example", entry["name"] ] }, "--format", "json", "--out", results ]
    timed_out = execute(command, dir: options[:gem], log: File.join(options[:out], "#{name}.log"), timeout: options[:timeout])
    Run.new(timed_out, File.file?(results) ? JSON.parse(File.read(results, encoding: "UTF-8")) : nil)
  rescue JSON::ParserError
    Run.new(false, nil)
  end

  # Whether the command had to be stopped.
  def execute(command, dir:, log:, timeout:)
    pid = Process.spawn(*command, chdir: dir, pgroup: true, in: File::NULL, %i[out err] => log)
    waiter = Process.detach(pid)
    return false if waiter.join(timeout)

    true
  ensure
    if waiter&.alive?
      %w[TERM KILL].each do |signal|
        Process.kill(signal, -pid)
        break if waiter.join(5)
      rescue Errno::ESRCH
        break
      end
    end
  end

  def report(results, problem, dir, out)
    counts = STATUSES.to_h { |status| [ status, results.count { |result| result["status"] == status } ] }
    verdict = if counts["survived"].positive? && problem.nil? then "failed"
    elsif problem || counts["timeout"].positive? || counts["error"].positive? then "blocked"
    else "passed"
    end
    File.write(File.join(dir, "faults.json"), "#{JSON.pretty_generate('verdict' => verdict, 'problem' => problem, 'counts' => counts, 'faults' => results)}\n")
    File.write(File.join(dir, "faults.md"), markdown(results, problem, counts))
    out.puts "::error::#{problem}" if problem
    out.puts "#{counts['detected']} of #{results.size} deliberate faults detected: #{verdict}"
    EXIT.fetch(verdict)
  end

  def markdown(results, problem, counts)
    rows = results.map do |result|
      cells = [ result["id"], result["change"], result["cases"].join(", "), result["status"], result["seconds"], result["details"].join("<br>") ]
      "| #{cells.map { |cell| cell.to_s.gsub(/[\\|]/) { |character| "\\#{character}" } }.join(' | ')} |"
    end
    <<~MARKDOWN
      ## Deliberate faults

      #{counts.map { |status, count| "#{count} #{status}" }.join(', ')}.#{" **Blocked:** #{problem}" if problem}

      | Fault | What it does | Tests that must fail | Result | Seconds | Details |
      | --- | --- | --- | --- | --- | --- |
      #{rows.join("\n")}
    MARKDOWN
  end
end

if $PROGRAM_NAME == __FILE__
  $stdout.sync = true # Each result shows up in CI's log when it is known.
  exit DeliberateFaults.run(ARGV)
end
