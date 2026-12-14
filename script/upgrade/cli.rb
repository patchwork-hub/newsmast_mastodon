# frozen_string_literal: true

require "json"
require "open3"
require "optparse"
require "time"
require_relative "run_store"
require_relative "inputs"

module NewsmastUpgrade
  # bin/upgrade: one command for a Mastodon upgrade cycle, with its state in
  # tmp/upgrade/<target>/<run-id>/state.json. See
  # docs/internal/mastodon-upgrade/RUNBOOK.md ("bin/upgrade").
  class CLI
    OK = 0
    FAILED = 1
    INVALID = 2
    BLOCKED = 3

    VERSION = /\A\d+\.\d+\.\d+\z/

    # The checks each command runs, in order, as steps of
    # script/upgrade/local_host_check.sh (plus host-diff, run here).
    PHASES = {
      "prepare" => %w[preflight fetch services],
      "analyze" => %w[preflight fetch intake method-drift override-drift compat-specs],
      "verify" => %w[gem-specs services host-bundle host-install host-diff host-db host-boot host-specs]
    }.freeze
    STEPS = PHASES.values.flatten.uniq.freeze

    # Steps that may run only after these passed on the current inputs. Both
    # pristine drift checks come before the installer writes to the host,
    # and the host diff policy before migrations.
    DEPENDS = {
      "intake" => %w[fetch],
      "method-drift" => %w[fetch],
      "override-drift" => %w[fetch],
      "host-bundle" => %w[fetch services method-drift override-drift],
      "host-install" => %w[host-bundle],
      "host-diff" => %w[host-install],
      "host-db" => %w[services host-diff],
      "host-boot" => %w[host-db],
      "host-specs" => %w[host-db]
    }.freeze

    # A run uses only services it starts itself, so endpoints inherited from
    # the shell are refused rather than risk migrating a shared database.
    INHERITED_ENDPOINT = /\A(?:[A-Z_]*DATABASE_URL|DB_HOST|DB_PORT|DB_USER|DB_PASS|DB_NAME|REDIS_URL|REDIS_HOST|ES_HOST)\z/

    COMMANDS = {
      "plan" => "Inspect the gem, the host pin and prerequisites, and start a run. Writes only the run's state.",
      "prepare" => "Fetch the pristine upstream tag and the host, and start services. --dry-run shows what it would do.",
      "analyze" => "Intake, method and override drift and compatibility specs against pristine upstream.",
      "verify" => "Gem specs, host install, host diff policy, migrations, boot and strict host specs.",
      "status" => "Show results, stale results, blockers and the next command. Read-only.",
      "report" => "Write report.json and report.md from recorded results, without rerunning checks."
    }.freeze

    def self.start(argv, **options) = new(**options).run(argv)

    # runner: ->(step, context) { { "status" => "passed"|"failed"|"blocked", "detail" => "..." } }
    # inputs: ->(gem_root:, host_root:) { Inputs hash }
    def initialize(gem_root: File.expand_path("../..", __dir__), out: $stdout, err: $stderr, runner: nil, inputs: nil,
                   clock: -> { Time.now.utc }, env: ENV)
      @gem_root = gem_root
      @env = env
      @out = out
      @err = err
      @runner = runner || ShellRunner.new(gem_root)
      @inputs = inputs || ->(gem_root:, host_root:) { Inputs.collect(gem_root: gem_root, host_root: host_root) }
      @clock = clock
    end

    def run(argv)
      command = argv.first
      return usage(OK) if [ nil, "-h", "--help", "help" ].include?(command)
      raise Error, "unknown command #{command.inspect}" unless COMMANDS.key?(command)

      options = parse(command, argv.drop(1))
      send("cmd_#{command}", options)
    rescue OptionParser::ParseError, Error => e
      @err.puts "bin/upgrade: #{e.message}"
      e.respond_to?(:exit_code) ? e.exit_code : INVALID
    end

    private

    def usage(code)
      @out.puts "Usage: bin/upgrade COMMAND --to X.Y.Z [options]\n\nCommands:"
      COMMANDS.each { |name, text| @out.puts format("  %-8s %s", name, text) }
      @out.puts "\nExit status: 0 success, 1 a check failed, 2 invalid invocation, 3 blocked (a prerequisite, a stale"
      @out.puts "or busy run). Run `bin/upgrade COMMAND --help` for a command's options."
      code
    end

    def parse(command, args)
      options = {}
      parser = OptionParser.new do |o|
        o.banner = "Usage: bin/upgrade #{command} --to X.Y.Z [options]\n#{COMMANDS[command]}"
        o.on("--to VERSION", "Target Mastodon version") { |v| options[:to] = version(v, "--to") }
        if command == "plan"
          o.on("--from VERSION", "Mastodon version the host runs now") { |v| options[:from] = version(v, "--from") }
          o.on("--host PATH", "A host checkout to inspect (read-only)") { |v| options[:host] = File.expand_path(v) }
        else
          o.on("--run ID", "The run to use, when there is more than one") { |v| options[:run] = v }
        end
        o.on("--dry-run", "Show what would happen, and change nothing") { options[:dry_run] = true } if command == "prepare"
        o.on("--only STEPS", Array, "Run only these steps") { |v| options[:only] = v } if PHASES.key?(command)
      end
      parser.parse!(args)
      raise OptionParser::NeedlessArgument, args.join(" ") unless args.empty?
      raise OptionParser::MissingArgument, "--to" unless options[:to]
      raise Error, "--from #{options[:from]} is not older than --to #{options[:to]}" if options[:from] && !older?(options[:from], options[:to])

      unknown = Array(options[:only]) - PHASES.fetch(command, [])
      raise Error, "#{command} has no step #{unknown.join(', ')} (steps: #{PHASES[command].join(', ')})" if unknown.any?

      options
    end

    def version(value, flag)
      value = value.delete_prefix("v")
      raise Error, "#{flag} #{value} is not a Mastodon version (X.Y.Z)" unless value.match?(VERSION)

      value
    end

    def older?(from, to) = Gem::Version.new(from) < Gem::Version.new(to)

    def store(options) = RunStore.new(@gem_root, options[:to])

    # --- plan ---------------------------------------------------------------

    def cmd_plan(options)
      raise Error, "--host #{options[:host]} is not a directory" if options[:host] && !File.directory?(options[:host])

      findings = plan_findings(options)
      run = store(options).create(now: @clock.call)
      run.locked do
        inputs = @inputs.call(gem_root: @gem_root, host_root: options[:host])
        run.write_state(
          "schema_version" => RunStore::SCHEMA_VERSION,
          "run_id" => run.id,
          "target" => options[:to],
          "from" => options[:from],
          "host_path" => options[:host],
          "created_at" => @clock.call.iso8601,
          "inputs" => inputs,
          "plan" => findings,
          "results" => {}
        )
      end

      @out.puts "# Upgrade plan: Mastodon #{options[:from] || '?'} to #{options[:to]}", ""
      @out.puts "Run #{run.id} (#{run.dir})", ""
      findings.each { |f| @out.puts "- #{f['level'].upcase}: #{f['message']}" }
      @out.puts "", "Next: bin/upgrade prepare --to #{options[:to]} --run #{run.id} --dry-run"
      findings.any? { |f| f["level"] == "blocker" } ? BLOCKED : OK
    end

    def plan_findings(options)
      findings = []
      add = ->(level, message) { findings << { "level" => level, "message" => message } }

      %w[git ruby bundle].each do |tool|
        add.call("blocker", "#{tool} is not on PATH") unless system("command -v #{tool} > /dev/null 2>&1")
      end

      target = gemspec_target
      if target == options[:to]
        add.call("info", "The gemspec already targets Mastodon #{target}.")
      else
        add.call("action", "The gemspec targets Mastodon #{target || '?'}; the upgrade moves it to #{options[:to]} (RUNBOOK Phase C).")
      end

      if options[:host]
        pin = host_pin(options[:host])
        add.call(pin ? "info" : "action", pin ? "The host pins #{pin}." : "The host Gemfile has no newsmast_mastodon entry.")
        host_version = host_mastodon_version(options[:host])
        if options[:from] && host_version && host_version != options[:from]
          add.call("blocker", "The host runs Mastodon #{host_version}, not --from #{options[:from]}.")
        elsif host_version
          add.call("info", "The host runs Mastodon #{host_version}.")
        end
      end

      previous = previous_runs(options[:to])
      add.call("info", "Earlier runs for #{options[:to]}: #{previous.join(', ')}. Use --run to resume one.") if previous.any?
      findings
    end

    def gemspec_target
      spec = Gem::Specification.load(File.join(@gem_root, "newsmast_mastodon.gemspec"))
      spec&.metadata&.fetch("mastodon_version_requirement", nil)
    end

    def host_pin(host)
      gemfile = File.join(host, "Gemfile")
      return nil unless File.file?(gemfile)

      File.read(gemfile)[/^\s*gem\s+["']newsmast_mastodon["'][^\n]*/]&.strip
    end

    def host_mastodon_version(host)
      path = File.join(host, "lib/mastodon/version.rb")
      return nil unless File.file?(path)

      source = File.read(path)
      parts = %w[major minor patch].map { |name| source[/def #{name}\s*\n?\s*(\d+)/, 1] }
      parts.all? ? parts.join(".") : nil
    end

    def previous_runs(target) = RunStore.new(@gem_root, target).run_ids

    # --- prepare / analyze / verify -----------------------------------------

    def cmd_prepare(options)
      return dry_run(options) if options[:dry_run]

      run_phase("prepare", options)
    end

    def cmd_analyze(options) = run_phase("analyze", options)

    def cmd_verify(options) = run_phase("verify", options)

    def dry_run(options)
      run = store(options).select(options[:run])
      state = run.state
      work = File.join(run.dir, "work")
      @out.puts "bin/upgrade prepare would, for run #{run.id}:"
      @out.puts "- clone upstream v#{state['target']} into #{work}/pristine and #{work}/host (network: github.com)"
      @out.puts "- start a throwaway PostgreSQL and Redis on Unix sockets under #{work}/services"
      @out.puts "- write logs under #{work}/logs and results into #{run.state_path}"
      @out.puts "It changes nothing in #{@gem_root}#{" or #{state['host_path']}" if state['host_path']}."
      OK
    end

    def run_phase(phase, options)
      run = store(options).select(options[:run])
      steps = options[:only] || PHASES.fetch(phase)
      inherited = @env.keys.grep(INHERITED_ENDPOINT).sort
      if inherited.any?
        raise Blocked, "#{inherited.join(', ')} #{inherited.size == 1 ? 'is' : 'are'} set. A run uses only the services " \
                       "it starts; unset them first."
      end

      run.locked do
        state = load_state(run)
        steps.each do |step|
          inputs = @inputs.call(gem_root: @gem_root, host_root: state["host_path"])
          result = unmet_dependency(state, step, Inputs.fingerprint(inputs)) ||
                   @runner.call(step, { "run_dir" => run.dir, "target" => state["target"], "from" => state["from"],
                                        "run_id" => run.id })
          state["results"][step] = result.slice("status", "detail").merge(
            "phase" => phase,
            "recorded_at" => @clock.call.iso8601,
            "inputs_fingerprint" => Inputs.fingerprint(inputs),
            "dirty" => inputs.dig("gem", "dirty") || inputs.dig("host", "dirty") || false
          )
          state["inputs"] = inputs
          run.write_state(state) # persisted after every step, so an interruption keeps what finished
          @out.puts format("%-7s %-15s %s", result["status"].upcase, step, result["detail"])
        end
        @runner.finish(phase, { "run_dir" => run.dir, "target" => state["target"] }) if @runner.respond_to?(:finish)
        statuses = steps.map { |step| state["results"][step]["status"] }
        if statuses.include?("failed") then FAILED
        elsif statuses.include?("blocked") then BLOCKED
        else OK
        end
      end
    end

    def unmet_dependency(state, step, fingerprint)
      DEPENDS.fetch(step, []).each do |dependency|
        result = state["results"][dependency]
        reason = dependency_problem(result, fingerprint)
        return { "status" => "blocked", "detail" => "needs #{dependency} (#{reason})" } if reason
      end
      nil
    end

    def dependency_problem(result, fingerprint)
      return "not run" if result.nil?
      return result["status"] if result["status"] != "passed"

      "stale" if result["inputs_fingerprint"] != fingerprint
    end

    def load_state(run)
      state = run.state or raise Error, "run #{run.id} has no state"
      unless state["schema_version"] == RunStore::SCHEMA_VERSION
        raise Error, "run #{run.id} has state schema #{state['schema_version'].inspect}; this bin/upgrade reads " \
                     "#{RunStore::SCHEMA_VERSION}. Start a new run with `bin/upgrade plan`."
      end

      state
    end

    # --- status / report ----------------------------------------------------

    def cmd_status(options)
      run = store(options).select(options[:run])
      report = build_report(run, load_state(run))
      @out.puts "Run #{run.id}: Mastodon #{report['from'] || '?'} to #{report['target']}, verdict #{report['verdict'].upcase}"
      report["steps"].each do |s|
        note = [ s["detail"], ("stale: #{s['stale_inputs'].join(', ')} changed" if s["stale"]), ("dirty tree" if s["dirty"]) ]
        @out.puts format("  %-9s %-15s %s", s["status"].upcase, s["step"], note.compact.join("; "))
      end
      report["blockers"].each { |b| @out.puts "Blocker: #{b}" }
      @out.puts "Next: #{report['next']}"
      OK
    end

    def cmd_report(options)
      run = store(options).select(options[:run])
      report = run.locked { build_report(run, load_state(run)) }
      run.write_atomic(File.join(run.dir, "report.json"), "#{JSON.pretty_generate(report)}\n")
      run.write_atomic(File.join(run.dir, "report.md"), markdown(report))
      @out.puts "Wrote #{File.join(run.dir, 'report.md')} and report.json (verdict #{report['verdict']})."
      OK
    end

    def build_report(run, state)
      current = @inputs.call(gem_root: @gem_root, host_root: state["host_path"])
      fingerprint = Inputs.fingerprint(current)
      changed = Inputs.changed(state["inputs"], current)
      steps = STEPS.map do |step|
        result = state["results"][step]
        next { "step" => step, "status" => "not run" } unless result

        stale = result["inputs_fingerprint"] != fingerprint
        result.merge("step" => step, "stale" => stale, "stale_inputs" => (stale ? changed : []))
      end

      blockers = state.fetch("plan", []).select { |f| f["level"] == "blocker" }.map { |f| f["message"] }
      failed = steps.select { |s| s["status"] == "failed" }
      stale = steps.select { |s| s["stale"] }
      missing = steps.select { |s| s["status"] == "not run" }
      incomplete = stale.any? || missing.any? || steps.any? { |s| s["status"] == "blocked" }
      verdict = "passed"
      verdict = "incomplete" if incomplete
      verdict = "failed" if failed.any? || blockers.any?

      {
        "schema_version" => RunStore::SCHEMA_VERSION,
        "run_id" => run.id,
        "target" => state["target"],
        "from" => state["from"],
        "generated_at" => @clock.call.iso8601,
        "verdict" => verdict,
        # Only a complete, current run on clean trees may back a release.
        "publishable" => verdict == "passed" && steps.none? { |s| s["dirty"] } && !current.dig("gem", "dirty"),
        "inputs" => current,
        "steps" => steps,
        "blockers" => blockers + failed.map { |s| "#{s['step']} failed: #{s['detail']}" },
        "next" => next_command(state, steps, run)
      }
    end

    def next_command(state, steps, run)
      by_step = steps.to_h { |s| [ s["step"], s ] }
      PHASES.each do |phase, phase_steps|
        todo = phase_steps.reject { |step| by_step[step]["status"] == "passed" && !by_step[step]["stale"] }
        next if todo.empty?

        only = todo.size == phase_steps.size ? "" : " --only #{todo.join(',')}"
        return "bin/upgrade #{phase} --to #{state['target']} --run #{run.id}#{only}"
      end
      "bin/upgrade report --to #{state['target']} --run #{run.id}"
    end

    def markdown(report)
      md = +"# Upgrade run #{report['run_id']}: Mastodon #{report['from'] || '?'} to #{report['target']}\n\n"
      md << "**Verdict: #{report['verdict']}** (publishable: #{report['publishable'] ? 'yes' : 'no'})\n\n"
      md << "- Gem commit: `#{report.dig('inputs', 'gem', 'commit')}`#{' (uncommitted changes)' if report.dig('inputs', 'gem', 'dirty')}\n"
      md << "- Host commit: `#{report.dig('inputs', 'host', 'commit')}`\n" if report.dig("inputs", "host")
      md << "- Generated: #{report['generated_at']}\n\n| Step | Status | Recorded | Detail |\n| --- | --- | --- | --- |\n"
      report["steps"].each do |s|
        status = s["status"] + (s["stale"] ? " (stale)" : "") + (s["dirty"] ? " (dirty tree)" : "")
        md << "| #{s['step']} | #{status} | #{s['recorded_at']} | #{s['detail'].to_s.gsub('|', '\\|')} |\n"
      end
      md << "\n## Blockers\n\n#{report['blockers'].map { |b| "- #{b}\n" }.join}" if report["blockers"].any?
      md << "\nNext: `#{report['next']}`\n"
    end
  end

  # Variables a step must not inherit: the script starts its own services.
  CLEAN_ENV = %w[DATABASE_URL DB_HOST DB_PORT DB_USER DB_PASS DB_NAME REDIS_URL REDIS_HOST ES_HOST].to_h { |k| [ k, nil ] }.freeze

  # Decides whether `prepare` may (re)create a run's work trees. It may reuse
  # them only when this run created them from the expected upstream, and may
  # reset the host only when its changes are what the installer generates;
  # anything else may be someone's work and is left alone.
  class WorkGuard
    def self.record(work, run_id, target)
      File.write(File.join(work, ShellRunner::OWNER), "#{JSON.generate('run_id' => run_id, 'target' => target)}\n")
    end

    def initialize(work, run_id, target, gem_root)
      @work = work
      @run_id = run_id
      @target = target
      @gem_root = gem_root
    end

    def problem
      pristine = File.join(@work, "pristine")
      host = File.join(@work, "host")
      return nil unless File.exist?(pristine) || File.exist?(host)

      owner = begin
        JSON.parse(File.read(File.join(@work, ShellRunner::OWNER)))
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end
      unless owner && owner["run_id"] == @run_id && owner["target"] == @target
        return "#{@work} holds trees this run did not create; use a new run"
      end

      if File.directory?(File.join(pristine, ".git"))
        origin = git(pristine, "remote", "get-url", "origin")
        return "#{pristine} fetches from #{origin.inspect}, not #{ShellRunner::UPSTREAM}" unless origin == ShellRunner::UPSTREAM
        return "#{pristine} has local changes; the drift checks need it pristine" unless git(pristine, "status", "--porcelain").empty?
      end
      host_problem(host)
    end

    private

    def host_problem(host)
      return nil unless File.exist?(File.join(host, ".git"))
      return nil if git(host, "status", "--porcelain").empty?

      out, status = Open3.capture2e(File.join(@gem_root, "bin/check-host-diff"), host, "--upstream", "v#{@target}",
                                    "--gem-root", @gem_root)
      # A partial install (missing copies, no marker) is fine to reset;
      # changes outside the generated files are not.
      foreign = out.lines.grep(/^  - /).grep(/not a generated artifact|changes model code|deletes an upstream|symlinks|mode is/)
      return nil if status.success? || foreign.empty?

      "#{host} has changes beyond what the installer generates, which prepare would discard: " \
        "#{foreign.first(3).map(&:strip).join(' ')}"
    end

    def git(dir, *args)
      out, _status = Open3.capture2e({ "GIT_OPTIONAL_LOCKS" => "0" }, "git", "-C", dir, *args)
      out.strip
    end
  end

  # Runs one step of script/upgrade/local_host_check.sh in the run's work
  # directory, and host-diff with bin/check-host-diff.
  class ShellRunner
    SCRIPT = "script/upgrade/local_host_check.sh"
    UPSTREAM = "https://github.com/mastodon/mastodon.git"
    OWNER = "owner.json"

    def initialize(gem_root)
      @gem_root = gem_root
    end

    def call(step, context)
      work = File.join(context["run_dir"], "work")
      return host_diff(work, context) if step == "host-diff"

      if step == "fetch"
        problem = WorkGuard.new(work, context["run_id"], context["target"], @gem_root).problem
        return { "status" => "blocked", "detail" => problem } if problem
      end

      args = [ File.join(@gem_root, SCRIPT), "--to", context["target"], "--workdir", work, "--only", step, "--keep-services" ]
      args += [ "--from", context["from"] ] if context["from"]
      _out, status = Open3.capture2e(CLEAN_ENV, *args)
      WorkGuard.record(work, context["run_id"], context["target"]) if step == "fetch" && status.success?
      summary = JSON.parse(File.read(File.join(work, "summary.json")))
      row = summary.fetch("steps").find { |s| s["step"] == step }
      return { "status" => "failed", "detail" => "no result (exit #{status.exitstatus}); see #{work}/logs" } unless row

      status_name = { "PASS" => "passed", "WARN" => "passed", "FAIL" => "failed", "SKIP" => "blocked" }.fetch(row["status"], "failed")
      detail = row["status"] == "WARN" ? "warning: #{row['detail']}" : row["detail"]
      { "status" => status_name, "detail" => detail }
    rescue Errno::ENOENT, JSON::ParserError => e
      { "status" => "failed", "detail" => "no summary from #{SCRIPT}: #{e.message}" }
    end

    def finish(phase, context)
      return unless phase == "verify"

      Open3.capture2e(File.join(@gem_root, SCRIPT), "--to", context["target"], "--workdir",
                      File.join(context["run_dir"], "work"), "--stop-services")
    end

    private

    def host_diff(work, context)
      host = File.join(work, "host")
      return { "status" => "blocked", "detail" => "needs host-install" } unless File.directory?(host)

      out, status = Open3.capture2e(File.join(@gem_root, "bin/check-host-diff"), host, "--upstream", "v#{context['target']}")
      File.write(File.join(work, "logs", "host-diff.log"), out) if File.directory?(File.join(work, "logs"))
      if status.success?
        { "status" => "passed", "detail" => "only generated files differ from v#{context['target']}" }
      else
        { "status" => "failed", "detail" => out.lines.grep(/^  - /).first(3).map(&:strip).join(" ") }
      end
    end
  end
end
