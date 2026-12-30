# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "optparse"
require "time"
require_relative "run_store"
require_relative "inputs"
require_relative "host_pin"
require_relative "evidence"
require_relative "search_service"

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
      "verify" => %w[gem-specs services search host-bundle host-install host-diff host-db host-boot host-specs]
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
      "search" => %w[services],
      "host-db" => %w[services search host-diff],
      "host-boot" => %w[host-db],
      "host-specs" => %w[host-db]
    }.freeze

    # A run uses only services it starts itself, so endpoints inherited from
    # the shell are refused rather than risk migrating a shared database.
    SERVICE_TOOLS = %w[initdb pg_ctl psql redis-server redis-cli].freeze

    # Mastodon reads separate cache and Sidekiq Redis endpoints
    # (lib/mastodon/redis_configuration.rb), so those are refused too.
    ENDPOINT_VARIABLES = (%w[DB_HOST DB_PORT DB_USER DB_PASS DB_NAME ES_HOST ES_PORT] +
                          [ "", "CACHE_", "SIDEKIQ_" ].product(%w[URL HOST PORT NAMESPACE SENTINELS SENTINEL_SERVICE])
                                                     .map { |prefix, part| "#{prefix}REDIS_#{part}" }).freeze
    INHERITED_ENDPOINT = /\A(?:[A-Z_]*DATABASE_URL|#{ENDPOINT_VARIABLES.join('|')})\z/

    # Steps that need the run's PostgreSQL and Redis running. verify stops
    # them when it finishes, so a retry of these starts them again.
    SERVICE_STEPS = %w[host-bundle host-db host-boot host-specs].freeze
    # The same for the run's search node, which verify also stops.
    SEARCH_STEPS = %w[host-db host-boot host-specs].freeze

    # Steps that rewrite a work tree or database that later steps build on:
    # rerunning one invalidates the results of the steps that depend on it.
    TREE_WRITERS = %w[fetch host-bundle host-install host-db].freeze

    COMMANDS = {
      "plan" => "Inspect the gem, the host pin and prerequisites, and start a run. Writes only the run's state.",
      "prepare" => "Fetch the pristine upstream tag and the host, and start services. --dry-run shows what it would do.",
      "analyze" => "Intake, method and override drift and compatibility specs against pristine upstream.",
      "verify" => "Gem specs, host install, host diff policy, migrations, boot and strict host specs.",
      "status" => "Show results, stale results, blockers and the next command. Read-only.",
      "report" => "Write report.json and report.md from recorded results, without rerunning checks.",
      "decide" => "Record a human decision on a gate (staging acceptance, production approval)."
    }.freeze

    def self.start(argv, **options) = new(**options).run(argv)

    # runner: ->(step, context) { { "status" => "passed"|"failed"|"blocked", "detail" => "..." } }
    # inputs: ->(gem_root:, host_root:) { Inputs hash }
    def initialize(gem_root: File.expand_path("../..", __dir__), out: $stdout, err: $stderr, runner: nil, inputs: nil,
                   clock: -> { Time.now.utc }, env: ENV, tool: nil, search: nil, work_trees: nil)
      @gem_root = gem_root
      @env = env
      @tool = tool || method(:on_path?)
      @search = search || -> { SearchService.unusable(env: env) }
      @out = out
      @err = err
      @runner = runner || ShellRunner.new(gem_root)
      @inputs = inputs || ->(gem_root:, host_root:) { Inputs.collect(gem_root: gem_root, host_root: host_root) }
      @clock = clock
      @work_trees = work_trees || ->(work) { Inputs.work_trees(work) }
    end

    def run(argv)
      started = @clock.call.iso8601
      code = dispatch(argv)
    ensure
      # code is nil when the command was interrupted.
      @run&.log_command("command" => argv.first, "only" => @only, "started_at" => started, "finished_at" => @clock.call.iso8601, "exit_code" => code)
    end

    private

    def dispatch(argv)
      command = argv.first
      return usage(OK) if [ nil, "-h", "--help", "help" ].include?(command)
      raise Error, "unknown command #{command.inspect}" unless COMMANDS.key?(command)

      options = parse(command, argv.drop(1))
      send("cmd_#{command}", options)
    rescue OptionParser::ParseError, Error => e
      @err.puts "bin/upgrade: #{e.message}"
      e.respond_to?(:exit_code) ? e.exit_code : INVALID
    end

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
        if command == "report"
          o.on("--require-publishable SHA", "Require a clean, passing run planned for this full gem commit") { |v| options[:candidate] = v }
        end
        if command == "decide"
          o.on("--gate GATE", Evidence::GATES.select { |g| g["decision"] }.map { |g| g["id"] }, "Gate to decide") { |v| options[:gate] = v }
          o.on("--decision DECISION", Evidence::DECISIONS, "approved or rejected") { |v| options[:decision] = v }
          o.on("--by NAME", "Who decided") { |v| options[:by] = v }
          o.on("--note TEXT", "Why, with a link to the evidence") { |v| options[:note] = v }
        end
        o.on("--only STEPS", Array, "Run only these steps") { |v| options[:only] = v } if PHASES.key?(command)
      end
      parser.parse!(args)
      raise OptionParser::NeedlessArgument, args.join(" ") unless args.empty?
      raise OptionParser::MissingArgument, "--to" unless options[:to]
      if options[:candidate]
        raise OptionParser::MissingArgument, "--run" unless options[:run]
        raise Error, "expected a full gem commit SHA" unless options[:candidate].match?(/\A[a-f0-9]{40}\z/)
      end
      if command == "decide"
        %i[gate decision by note].each { |key| raise OptionParser::MissingArgument, "--#{key}" if options[key].to_s.strip.empty? }
      end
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

      findings, pin = plan_findings(options)
      run = @run = store(options).create(now: @clock.call)
      run.locked do
        inputs = @inputs.call(gem_root: @gem_root, host_root: options[:host])
        run.write_state(
          "schema_version" => RunStore::SCHEMA_VERSION,
          "run_id" => run.id,
          "target" => options[:to],
          "from" => options[:from],
          "host_path" => options[:host],
          "host_pin" => pin,
          "planned_gem" => inputs["gem"],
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
      # A host pin can hold an authenticated Git URL.
      add = ->(level, message) { findings << { "level" => level, "message" => Evidence.redact(message, @env) } }

      %w[git ruby bundle].each { |tool| add.call("blocker", "#{tool} is not on PATH") unless @tool.call(tool) }
      missing = SERVICE_TOOLS.reject { |tool| @tool.call(tool) }
      if missing.any?
        add.call("blocker", "#{missing.join(', ')} not on PATH: prepare and verify start their own PostgreSQL and Redis " \
                            "and check who they are connected to (install PostgreSQL and Redis).")
      end
      if !Evidence.not_applicable(Evidence.load_policy(@gem_root)).key?("search") && (problem = @search.call)
        add.call("blocker", "#{problem}. verify needs a search engine for the host steps.")
      end
      release_line_findings(options).each { |level, message| add.call(level, message) }

      target = gemspec_target
      if target == options[:to]
        add.call("info", "The gemspec already targets Mastodon #{target}.")
      else
        add.call("action", "The gemspec targets Mastodon #{target || '?'}; the upgrade moves it to #{options[:to]} (RUNBOOK Phase C).")
      end

      if options[:host]
        host_version = host_mastodon_version(options[:host])
        if !host_version
          add.call("blocker", "Cannot determine the host Mastodon version.")
        elsif host_version != options[:from]
          add.call("blocker", "The host runs Mastodon #{host_version}, not --from #{options[:from] || '(missing)'}.")
        end
        begin
          pin = HostPin.read(options[:host], @gem_root, host_version)
          add.call("info", "Host Mastodon #{host_version} locks #{pin['tag']} at #{pin['revision']} (#{pin['repository']}).")
        rescue Blocked => e
          add.call("blocker", e.message)
        end
      else
        add.call("info", "Gem rehearsal only. No tenant baseline verified.")
      end

      previous = previous_runs(options[:to])
      add.call("info", "Earlier runs for #{options[:to]}: #{previous.join(', ')}. Use --run to resume one.") if previous.any?
      [ findings, pin ]
    end

    # The gem checkout should be on a short-lived branch, never the release
    # line itself, and the previous release on --from's line must be known.
    def release_line_findings(options)
      findings = []
      branch = git_out("rev-parse", "--abbrev-ref", "HEAD")
      if branch.match?(/\Amastodon-\d+\.\d+\.\d+\z/)
        findings << [ "action", "The gem checkout is on the release line #{branch}. Make upgrade changes on a short-lived " \
                                "branch and merge them by pull request; nothing is pushed to a release line directly." ]
      elsif branch == "HEAD"
        findings << [ "info", "The gem checkout is on a detached HEAD." ]
      else
        findings << [ "info", "The gem checkout is on #{branch}." ]
      end
      return findings unless options[:from]

      tags = git_out("tag", "--list", "v#{options[:from]}.*").split("\n").grep(/\Av\d+\.\d+\.\d+\.\d+\z/)
      latest = tags.max_by { |tag| Gem::Version.new(tag.delete_prefix("v")) }
      findings << if latest
                    [ "info", "The latest gem release for Mastodon #{options[:from]} here is #{latest}." ]
      else
                    [ "blocker", "No v#{options[:from]}.N tag in this checkout, so what the host runs now is unknown. " \
                                 "Fetch tags (git fetch --tags) or check --from." ]
      end
      findings
    end

    # Whether an executable of this name is on PATH (no shell involved).
    def on_path?(name)
      @env.fetch("PATH", ENV.fetch("PATH", "")).split(File::PATH_SEPARATOR).any? do |dir|
        path = File.join(dir, name)
        File.file?(path) && File.executable?(path)
      end
    end

    def git_out(*args)
      out, _status = Open3.capture2e({ "GIT_OPTIONAL_LOCKS" => "0" }, "git", "-C", @gem_root, *args)
      out.strip
    end

    def gemspec_target
      spec = Gem::Specification.load(File.join(@gem_root, "newsmast_mastodon.gemspec"))
      spec&.metadata&.fetch("mastodon_version_requirement", nil)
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
      run = @run = store(options).select(options[:run])
      @only = options[:only]
      steps = options[:only] || PHASES.fetch(phase)
      inherited = @env.keys.grep(INHERITED_ENDPOINT).sort
      if inherited.any?
        raise Blocked, "#{inherited.join(', ')} #{inherited.size == 1 ? 'is' : 'are'} set. A run uses only the services " \
                       "it starts; unset them first."
      end

      not_applicable = Evidence.not_applicable(Evidence.load_policy(@gem_root))
      run.locked do
        state = load_state(run)
        invalidate_drifted(state, run)
        steps.each do |step|
          if not_applicable.key?(step)
            @out.puts format("%-7s %-15s %s", "N/A", step, not_applicable[step])
            next
          end

          inputs = @inputs.call(gem_root: @gem_root, host_root: state["host_path"])
          started = @clock.call.iso8601
          blocked = unmet_dependency(state, step, Inputs.fingerprint(inputs), not_applicable)
          begin_rewrite(run, state, step, phase, started, inputs) if blocked.nil? && TREE_WRITERS.include?(step)
          result = blocked ||
                   @runner.call(step, { "run_dir" => run.dir, "target" => state["target"], "from" => state["from"],
                                        "run_id" => run.id })
          invalidate_dependents(state, step) if blocked.nil? && result["status"] != "passed"
          record = result.slice("status", "command", "exit_code", "counts", "seed", "evidence", "facts")
          record["detail"] = Evidence.redact(result["detail"], @env)
          record["command"] = Evidence.redact(record["command"], @env) if record["command"]
          state["results"][step] = record.merge(
            "phase" => phase,
            "started_at" => result["started_at"] || started,
            "finished_at" => result["finished_at"] || @clock.call.iso8601,
            "inputs_fingerprint" => Inputs.fingerprint(inputs),
            "dirty" => inputs.dig("gem", "dirty") || inputs.dig("host", "dirty") || false
          )
          state["inputs"] = inputs
          state["work_trees"] = @work_trees.call(work_dir(run)) # what bin/upgrade itself left in work/
          run.write_state(state) # persisted after every step, so an interruption keeps what finished
          @out.puts format("%-7s %-15s %s", result["status"].upcase, step, record["detail"])
        end
        @runner.finish(phase, { "run_dir" => run.dir, "target" => state["target"], "run_id" => run.id }) if @runner.respond_to?(:finish)
        statuses = (steps - not_applicable.keys).map { |step| state["results"][step]["status"] }
        if statuses.include?("failed") then FAILED
        elsif statuses.include?("blocked") then BLOCKED
        else OK
        end
      end
    end

    # Checks every prerequisite of the step, direct or not, nearest first.
    def unmet_dependency(state, step, fingerprint, not_applicable)
      prerequisites(step).each do |dependency|
        next if not_applicable.key?(dependency)

        reason = dependency_problem(state["results"][dependency], fingerprint)
        return { "status" => "blocked", "detail" => "needs #{dependency} (#{reason})" } if reason
      end
      nil
    end

    def prerequisites(step, seen = [])
      DEPENDS.fetch(step, []).each do |dependency|
        next if seen.include?(dependency)

        seen << dependency
        prerequisites(dependency, seen)
      end
      seen
    end

    def dependents(step) = DEPENDS.keys.select { |other| prerequisites(other).include?(step) }

    def dependency_problem(result, fingerprint)
      return "not run" if result.nil?
      return result["status"] if result["status"] != "passed"
      return "stale: #{result['invalidated_by']}" if result["invalidated_by"]

      "stale" if result["inputs_fingerprint"] != fingerprint
    end

    # A rerun prerequisite may have reset what its dependents checked (fetch
    # resets the host), so their results no longer count.
    def invalidate_dependents(state, step)
      dependents(step).each do |dependent|
        result = state["results"][dependent]
        result["invalidated_by"] ||= "#{step} reran" if result
      end
    end

    # A step that rewrites a work tree or the database makes the earlier
    # results for it untrue as soon as it starts. That is saved first, so an
    # interrupted rerun leaves no old pass behind.
    def begin_rewrite(run, state, step, phase, started, inputs)
      invalidate_dependents(state, step)
      state["results"][step] = {
        "status" => "pending", "detail" => "started but did not finish; run it again", "phase" => phase,
        "started_at" => started, "inputs_fingerprint" => Inputs.fingerprint(inputs)
      }
      run.write_state(state)
    end

    # Results that depend on a work tree changed outside bin/upgrade since
    # its last step (an edit, a reset) no longer count.
    def invalidate_drifted(state, run)
      drifted = Evidence.drifted_trees(state["work_trees"], @work_trees.call(work_dir(run)))
      return if drifted.empty?

      state["results"].each do |step, result|
        tree = (drifted & Evidence::TREES.fetch(step, [])).first
        result["invalidated_by"] ||= "work/#{tree} changed outside bin/upgrade" if tree
      end
      state["work_trees"] = @work_trees.call(work_dir(run))
      run.write_state(state)
    end

    def work_dir(run) = File.join(run.dir, "work")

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
      report["checks"].each do |c|
        note = [ c["detail"], ("#{c['stale_inputs'].join(', ')} changed" if c["status"] == "stale"), ("dirty tree" if c["dirty"]) ]
        @out.puts format("  %-14s %-15s %s", c["status"].upcase, c["id"], note.compact.join("; "))
      end
      report["gates"].each { |g| @out.puts format("Gate %-20s %s (%s)", g["id"], g["status"], g["detail"]) }
      report["blockers"].each { |b| @out.puts "Blocker: #{b}" }
      @out.puts "Next: #{report['next']}"
      OK
    end

    def cmd_report(options)
      run = @run = store(options).select(options[:run])
      run.locked do
        state = load_state(run)
        report = build_report(run, state)
        if options[:candidate]
          problem = candidate_problem(options[:candidate], state, report)
          report["candidate_check"] = { "sha" => options[:candidate], "passed" => problem.nil?, "problem" => problem }
        end
        md_path = File.join(run.dir, "report.md")
        notes = Evidence.reviewer_notes(File.file?(md_path) ? File.read(md_path) : nil)
        run.write_atomic(File.join(run.dir, "report.json"), "#{JSON.pretty_generate(report)}\n")
        run.write_atomic(md_path, Evidence.markdown(report, notes: notes))
        @out.puts "Wrote #{md_path} and report.json (verdict #{report['verdict']})."
        raise Blocked, problem if problem

        @out.puts "Local evidence verified for #{options[:candidate]}. CI and human approvals remain separate." if options[:candidate]
        @out.puts "To keep it, copy it to docs/internal/mastodon-upgrade/reports/report-#{report['target']}.md in a pull request."
      end
      OK
    end

    def candidate_problem(sha, state, report)
      unless state.dig("planned_gem", "commit") == sha && state.dig("planned_gem", "dirty") == false &&
             report.dig("inputs", "gem", "commit") == sha && state["host_pin"] == report["host_pin"]
        return "Start a fresh plan on the clean candidate with the intended host pin."
      end
      return "Report is not publishable. Inspect status and the recorded blockers." unless report["publishable"]
      return "The supplied tenant checkout has local changes." if report.dig("inputs", "host", "dirty")

      report["checks"].each do |check|
        next unless %w[compat-specs gem-specs host-specs].include?(check["id"]) && check["status"] == "passed"

        counts = check["counts"]
        next if counts && counts["failures"] == 0 && counts["examples"].is_a?(Integer) &&
                counts["pending"].is_a?(Integer) && counts["pending"].between?(0, counts["examples"] - 1)

        return "#{check['id']} needs passing examples and recorded counts."
      end
      nil
    end

    def cmd_decide(options)
      run = @run = store(options).select(options[:run])
      run.locked do
        state = load_state(run)
        inputs = @inputs.call(gem_root: @gem_root, host_root: state["host_path"])
        (state["decisions"] ||= []) << {
          "gate" => options[:gate], "decision" => options[:decision], "by" => options[:by],
          "note" => Evidence.redact(options[:note], @env), "at" => @clock.call.iso8601,
          # The decision is about these inputs; changing them needs a new one.
          "inputs_fingerprint" => Evidence.decision_fingerprint(inputs, @work_trees.call(work_dir(run))),
          "gem_commit" => inputs.dig("gem", "commit")
        }
        run.write_state(state)
      end
      @out.puts "Recorded #{options[:decision]} for #{options[:gate]} on run #{run.id}."
      OK
    end

    def build_report(run, state)
      inputs = @inputs.call(gem_root: @gem_root, host_root: state["host_path"])
      policy = Evidence.load_policy(@gem_root)
      not_applicable = Evidence.not_applicable(policy)
      # Planning blockers (a missing tool, an unknown previous release) are
      # checked again: one fixed since `plan` no longer vetoes the verdict.
      plan, pin = plan_findings({ to: state["target"], from: state["from"], host: state["host_path"] })
      # Planning expects the gemspec to lag behind, but a gem that still
      # targets another version refuses to boot on this one.
      unless (target = gemspec_target) == state["target"]
        plan << { "level" => "blocker", "message" => "The gemspec targets Mastodon #{target || '?'}, not #{state['target']}." }
      end
      report = Evidence.build(run_id: run.id, state: state, inputs: inputs, not_applicable: not_applicable, policy: policy,
                              plan: plan, work_trees: @work_trees.call(work_dir(run)))
      report.merge("host_pin" => pin, "next" => next_command(state, report["checks"], run, not_applicable))
    end

    def next_command(state, checks, run, not_applicable = {})
      by_id = checks.to_h { |c| [ c["id"], c ] }
      PHASES.each do |phase, phase_steps|
        todo = phase_steps.reject { |step| %w[passed not_applicable].include?(by_id[step]["status"]) }
        next if todo.empty?

        # verify stops the services and the search node when it ends, so a
        # retry that needs them starts them again.
        { "services" => SERVICE_STEPS, "search" => SEARCH_STEPS }.each do |service, needing|
          next unless phase_steps.include?(service) && !not_applicable.key?(service) && todo.intersect?(needing)

          todo = phase_steps & (todo + [ service ])
        end
        only = todo.size == phase_steps.size ? "" : " --only #{todo.join(',')}"
        return "bin/upgrade #{phase} --to #{state['target']} --run #{run.id}#{only}"
      end
      "bin/upgrade report --to #{state['target']} --run #{run.id}"
    end
  end

  # Variables a step must not inherit: the script starts its own services.
  # The search port is set only from the run's own recorded node.
  CLEAN_ENV = ([ "DATABASE_URL", SearchService::PORT_VARIABLE ] + CLI::ENDPOINT_VARIABLES).to_h { |k| [ k, nil ] }.freeze

  # Confirms, before a step writes to a database, that the PostgreSQL and
  # Redis on the run's sockets are the ones this run started: PostgreSQL's
  # data directory and Redis's working directory must be inside the run's
  # work/services. Mirrors the socket directory of local_host_check.sh.
  class ServiceIdentity
    MUTATING_STEPS = %w[host-db host-specs].freeze

    def self.socket_dir(work, env: ENV, uid: Process.uid)
      require "digest"
      base = env.fetch("TMPDIR", "/tmp").to_s
      base = "/tmp" if base.empty?
      File.join(base.chomp("/"), "nmup-#{Digest::SHA256.hexdigest("#{uid}:#{work}")[0, 12]}")
    end

    # capture: ->(*command) { [output, success] }
    def initialize(work, capture: nil, env: ENV)
      @work = work
      @sockets = self.class.socket_dir(work, env: env)
      @capture = capture || lambda do |*command|
        Open3.capture2e(*command).then { |out, st| [ out, st.success? ] }
      rescue SystemCallError => e
        [ "#{command.first}: #{e.message}", false ]
      end
    end

    def problem
      services = File.join(@work, "services")
      pg_out, pg_ok = @capture.call("psql", "-h", @sockets, "-p", "5432", "-U", "postgres", "-d", "postgres", "-Atc",
                                    "SHOW data_directory")
      return "cannot reach the run's PostgreSQL on #{@sockets}: #{pg_out.strip.lines.first}" unless pg_ok
      return "the PostgreSQL on #{@sockets} serves #{pg_out.strip}, not this run's" unless inside?(pg_out.strip, File.join(services, "postgres"))

      redis_out, redis_ok = @capture.call("redis-cli", "-s", File.join(@sockets, "redis.sock"), "CONFIG", "GET", "dir")
      return "cannot reach the run's Redis on #{@sockets}: #{redis_out.strip.lines.first}" unless redis_ok

      dir = redis_out.lines.map(&:strip)[1].to_s
      return "the Redis on #{@sockets} works in #{dir.inspect}, not this run's" unless inside?(dir, services)

      nil
    end

    private

    def inside?(path, expected)
      return false if path.empty?

      File.realpath(path) == File.realpath(expected)
    rescue Errno::ENOENT
      false
    end
  end

  # Decides whether `prepare` may (re)create a run's work trees. It may reuse
  # them only when this run created them from the expected upstream, and may
  # reset the host only when its changes are what the installer generates;
  # anything else may be someone's work and is left alone.
  class WorkGuard
    # Records who owns the work trees and the commits they were made from:
    # the upstream tag's commit (pristine) and the host snapshot's.
    def self.record(work, run_id, target)
      head = ->(dir) { Open3.capture2e("git", "-C", File.join(work, dir), "rev-parse", "HEAD").then { |out, st| st.success? ? out.strip : nil } }
      owner = { "run_id" => run_id, "target" => target, "pristine_commit" => head.call("pristine"), "host_commit" => head.call("host") }
      File.write(File.join(work, ShellRunner::OWNER), "#{JSON.generate(owner)}\n")
    end

    # Claims the work directory for the run before fetch creates anything in
    # it, so an interrupted fetch can resume. Commits recorded by an earlier
    # complete fetch are kept; a new claim has none yet.
    def self.claim(work, run_id, target)
      FileUtils.mkdir_p(work)
      path = File.join(work, ShellRunner::OWNER)
      owner = begin
        JSON.parse(File.read(path))
      rescue Errno::ENOENT, JSON::ParserError
        {}
      end
      owner = {} unless owner["run_id"] == run_id && owner["target"] == target
      claim = { "run_id" => run_id, "target" => target, "pristine_commit" => owner["pristine_commit"],
                "host_commit" => owner["host_commit"] }
      File.write(path, "#{JSON.generate(claim)}\n")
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
        # Before a fetch completes (no commit recorded) the clone may have no
        # checkout yet; fetch checks out the tag and cleans it.
        if owner["pristine_commit"] && !git(pristine, "status", "--porcelain").empty?
          return "#{pristine} has local changes; the drift checks need it pristine"
        end
        moved = moved(pristine, owner["pristine_commit"])
        return "#{pristine} is at #{moved}, not the v#{@target} commit #{owner['pristine_commit']} it was made from" if moved
      end
      if File.exist?(File.join(host, ".git")) && (moved = moved(host, owner["host_commit"]))
        return "#{host} is at #{moved}, not the snapshot #{owner['host_commit']} it was made from; someone else is using it"
      end
      host_problem(host)
    end

    private

    # The commit dir is at, when it differs from the recorded one.
    def moved(dir, recorded)
      return nil unless recorded

      head = git(dir, "rev-parse", "HEAD")
      head == recorded ? nil : head
    end

    # What the host diff checker says of an install that is missing or
    # incomplete, and nothing else: those are fine to reset.
    INCOMPLETE_INSTALL = [
      /\A[^:]+: is not what newsmast_mastodon:install writes; run the installer\z/,
      /\A[^:]+: is missing: run bin\/rails newsmast_mastodon:install\z/,
      /\AGemfile: does not add newsmast_mastodon\z/
    ].freeze

    def host_problem(host)
      return nil unless File.exist?(File.join(host, ".git"))
      return nil if git(host, "status", "--porcelain").empty?

      out, status = Open3.capture2e(File.join(@gem_root, "bin/check-host-diff"), host, "--upstream", "v#{@target}",
                                    "--gem-root", @gem_root)
      return nil if status.success?

      # Reset only a partial install. An edited copy, a Gemfile edit, any
      # other violation or a checker error may be someone's work.
      violations = out.lines.grep(/^  - /).map { |line| line.strip.delete_prefix("- ") }
      if status.exitstatus != 1 || violations.empty?
        return "#{host} has changes and bin/check-host-diff could not check them (exit #{status.exitstatus}: " \
               "#{out.strip.lines.last.to_s.strip}); prepare would discard them"
      end
      foreign = violations.reject { |v| INCOMPLETE_INSTALL.any? { |pattern| v.match?(pattern) } }
      return nil if foreign.empty?

      "#{host} has changes beyond what the installer generates, which prepare would discard: " \
        "#{foreign.first(3).join('; ')}"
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

        WorkGuard.claim(work, context["run_id"], context["target"])
      end
      search = SearchService.new(work, context["run_id"])
      return search.start if step == "search"

      if ServiceIdentity::MUTATING_STEPS.include?(step) && (problem = ServiceIdentity.new(work).problem || search.problem)
        return { "status" => "blocked", "detail" => "#{problem}; nothing was written" }
      end

      args = [ File.join(@gem_root, SCRIPT), "--to", context["target"], "--workdir", work, "--only", step, "--keep-services" ]
      args += [ "--from", context["from"] ] if context["from"]
      started = Time.now.utc.iso8601
      # A summary left by an earlier invocation must not stand in for this one.
      FileUtils.rm_f(File.join(work, "summary.json"))
      _out, status = Open3.capture2e(CLEAN_ENV.merge(search.host_env), *args)
      base = { "command" => "#{SCRIPT} #{args.drop(1).join(' ')}", "exit_code" => status.exitstatus,
               "started_at" => started, "finished_at" => Time.now.utc.iso8601, "evidence" => "work/logs/#{step}.log" }
      WorkGuard.record(work, context["run_id"], context["target"]) if step == "fetch" && status.success?
      summary = JSON.parse(File.read(File.join(work, "summary.json")))
      row = summary.fetch("steps").find { |s| s["step"] == step }
      return base.merge("status" => "failed", "detail" => "no result (exit #{status.exitstatus}); see #{work}/logs") unless row

      status_name = { "PASS" => "passed", "WARN" => "passed", "FAIL" => "failed", "SKIP" => "blocked" }.fetch(row["status"], "failed")
      detail = row["status"] == "WARN" ? "warning: #{row['detail']}" : row["detail"]
      if step == "host-specs" && status_name == "passed" && (problem = host_specs_problem(work, context["target"]))
        status_name = "failed"
        detail = "#{row['detail']}; not valid evidence: #{problem}"
      end
      result = base.merge("status" => status_name, "detail" => detail).merge(rspec_facts(work, step, row["detail"]))
      facts = step_facts(work, step, context)
      facts ? result.merge("facts" => facts) : result
    rescue Errno::ENOENT, JSON::ParserError => e
      { "status" => "failed", "detail" => "no summary from #{SCRIPT}: #{e.message}" }
    end

    # What the report lists from a step: the migrations upstream added
    # (intake), and how the policy's required regressions ran (host-specs).
    def step_facts(work, step, context)
      case step
      when "intake"
        return nil unless context["from"]

        out, status = Open3.capture2e("git", "-C", File.join(work, "pristine"), "diff", "--name-only", "--diff-filter=A",
                                      "v#{context['from']}", "v#{context['target']}", "--", "db/migrate", "db/post_migrate")
        status.success? ? { "migrations" => out.split("\n").sort } : nil
      when "host-specs"
        json = File.join(work, "logs", "host-specs.json")
        File.file?(json) ? { "examples" => required_examples(JSON.parse(File.read(json))) } : nil
      end
    rescue JSON::ParserError
      nil
    end

    # Per spec file the policy requires in the host suite: how many of its
    # examples ran, failed and were pending.
    def required_examples(report)
      policy = Evidence.load_policy(@gem_root)
      Array(policy.dig("suites", "host", "required")).to_h do |entry|
        file = entry["file"]
        examples = Array(report["examples"]).select { |e| e["file_path"].to_s.delete_prefix("./") == file }
        [ file, %w[passed failed pending].to_h { |st| [ st, examples.count { |e| e["status"] == st } ] } ]
      end
    end

    # Counts from the step's detail ("N examples, F failures, P pending, L
    # load errors") and the seed from its RSpec JSON report.
    def rspec_facts(work, step, detail)
      match = detail.to_s.match(/(\d+) examples, (\d+) failures, (\d+) pending/)
      return {} unless match

      facts = { "counts" => %w[examples failures pending].zip(match.captures.map(&:to_i)).to_h }
      json = File.join(work, "logs", "#{step}.json")
      facts["seed"] = JSON.parse(File.read(json))["seed"] if File.file?(json)
      facts
    rescue JSON::ParserError
      facts
    end

    # The host suite counts only when script/ci/check_spec_results.rb accepts
    # its report and boot identity under config/upgrade_policy.yml: every
    # pending example approved, every required regression passed, and the
    # suite booted in strict host mode on the target. nil when it does.
    def host_specs_problem(work, target)
      logs = File.join(work, "logs")
      out, status = Open3.capture2e(
        RbConfig.ruby, File.join(@gem_root, "script/ci/check_spec_results.rb"), "--suite", "host",
        "--results", File.join(logs, "host-specs.json"), "--identity", File.join(logs, "host-specs.identity.json"),
        "--exit-code", "0", "--policy", File.join(@gem_root, "config/upgrade_policy.yml"),
        "--expect-mastodon-version", target
      )
      File.write(File.join(logs, "host-specs.check.log"), out) if File.directory?(logs)
      return nil if status.success?

      errors = out.lines.grep(/^::error::/).map { |line| line.delete_prefix("::error::").strip }
      errors.empty? ? "check_spec_results.rb exited #{status.exitstatus}" : errors.first(3).join("; ")
    end

    def finish(phase, context)
      return unless phase == "verify"

      SearchService.new(File.join(context["run_dir"], "work"), context["run_id"]).stop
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
