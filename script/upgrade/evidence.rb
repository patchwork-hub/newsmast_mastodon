# frozen_string_literal: true

require "date"
require "digest"
require "json"
require "yaml"
require_relative "inputs"

module NewsmastUpgrade
  # Turns a run's recorded results into the versioned evidence report
  # (report.json) and its Markdown rendering (report.md). Pure: the same
  # state, inputs, policy and decisions always give the same report.
  module Evidence
    SCHEMA_VERSION = 1
    STATUSES = %w[pending passed failed blocked stale not_applicable].freeze

    SCOPES = {
      "preflight" => "gem", "fetch" => "upstream", "intake" => "upstream", "method-drift" => "gem",
      "override-drift" => "gem", "compat-specs" => "gem", "gem-specs" => "gem", "services" => "run", "search" => "run",
      "host-bundle" => "host", "host-install" => "host", "host-diff" => "host", "host-db" => "host",
      "host-boot" => "host", "host-specs" => "host"
    }.freeze

    # Gates in order. A gate is ready only when its checks (or a human
    # decision) say so and every earlier gate is ready: a later stage never
    # stands in for a missing earlier one.
    GATES = [
      { "id" => "gem_release", "title" => "Gem release readiness",
        "checks" => %w[preflight fetch intake method-drift override-drift compat-specs gem-specs] },
      { "id" => "host_readiness", "title" => "Host readiness",
        "checks" => %w[services search host-bundle host-install host-diff host-db host-boot host-specs] },
      { "id" => "staging_acceptance", "title" => "Staging acceptance", "decision" => true },
      { "id" => "production_approval", "title" => "Production approval", "decision" => true }
    ].freeze
    GATE_IDS = GATES.map { |g| g["id"] }.freeze

    # The run-owned work trees each check's result depends on. A result is
    # stale when its tree changed outside bin/upgrade after it ran.
    TREES = {
      "fetch" => %w[pristine host], "intake" => %w[pristine], "method-drift" => %w[pristine],
      "override-drift" => %w[pristine], "compat-specs" => %w[pristine], "host-bundle" => %w[host],
      "host-install" => %w[host], "host-diff" => %w[host], "host-db" => %w[host], "host-boot" => %w[host],
      "host-specs" => %w[host]
    }.freeze
    DECISIONS = %w[approved rejected].freeze

    URL_USERINFO = %r{(\b[a-z][a-z0-9+.-]*://)[^/\s@]+@}i
    SECRET_NAME = /PASS|SECRET|TOKEN|KEY|CREDENTIAL|PRIVATE/i
    SECRET_ARGUMENT = /(--?[a-z0-9-]*(?:password|secret|token|key)[a-z0-9-]*[= ])\S+/i

    module_function

    # Steps the policy declares not applicable, each with a reason:
    #   upgrade_steps:
    #     not_applicable:
    #       - step: host-boot
    #         reason: ...
    def not_applicable(policy)
      entries = policy.is_a?(Hash) ? Array(policy.dig("upgrade_steps", "not_applicable")) : []
      entries.to_h do |entry|
        step, reason = entry.values_at("step", "reason") if entry.is_a?(Hash)
        raise Error, "upgrade_steps.not_applicable: unknown step #{step.inspect}" unless SCOPES.key?(step)
        raise Error, "upgrade_steps.not_applicable: #{step} needs a reason" if reason.to_s.strip.empty?

        [ step, reason.strip ]
      end
    end

    def load_policy(gem_root)
      path = File.join(gem_root, "config/upgrade_policy.yml")
      File.file?(path) ? YAML.safe_load_file(path, permitted_classes: [ Date ]) : {}
    end

    # What a human decision is about: the check inputs and the run's work
    # trees. A decision recorded on other inputs no longer counts.
    def decision_fingerprint(inputs, work_trees)
      Digest::SHA256.hexdigest(JSON.generate([ Inputs.fingerprint(inputs), Inputs.canonical(work_trees.to_h) ]))
    end

    # Work trees (pristine, host) that differ from what bin/upgrade last left.
    def drifted_trees(recorded, current)
      return [] unless recorded

      (recorded.keys | current.keys).sort.reject { |tree| recorded[tree] == current[tree] }
    end

    # plan: the planning findings as they apply now (tools, tags), when the
    # caller re-checked them; the ones recorded by `plan` are kept as history.
    # work_trees: the run's current work tree digests.
    def build(run_id:, state:, inputs:, not_applicable: {}, policy: {}, plan: nil, work_trees: {})
      fingerprint = Inputs.fingerprint(inputs)
      changed = Inputs.changed(state["inputs"], inputs)
      drifted = drifted_trees(state["work_trees"], work_trees)
      checks = SCOPES.keys.map do |id|
        check(id, state["results"][id], fingerprint, changed, not_applicable[id], drifted & TREES.fetch(id, []))
      end
      by_id = checks.to_h { |c| [ c["id"], c ] }
      decisions = Array(state["decisions"])
      gates = gates(by_id, decisions, decision_fingerprint(inputs, work_trees))
      blockers = Array(plan || state["plan"]).select { |f| f["level"] == "blocker" }.map { |f| f["message"] }
      blockers += checks.select { |c| c["status"] == "failed" }.map { |c| "#{c['id']} failed: #{c['detail']}" }
      # An exempted host suite is no evidence, not even a result from before.
      host_specs = state.dig("results", "host-specs") unless not_applicable.key?("host-specs")
      security = security(policy, host_specs)
      # "not run" is merely incomplete while host-specs still has to pass.
      specs_settled = %w[passed not_applicable].include?(by_id["host-specs"]["status"])
      security.each do |r|
        next if r["status"] == "passed" || (r["status"] == "not run" && !specs_settled)

        blockers << "#{r['file']} (required regression) #{r['status']}"
      end
      verdict = verdict(checks, blockers)

      {
        "schema_version" => SCHEMA_VERSION,
        "run_id" => run_id,
        "from" => state["from"],
        "target" => state["target"],
        "as_of" => checks.filter_map { |c| c["finished_at"] }.max,
        "verdict" => verdict,
        # Only a complete, current run on clean trees may back a release.
        "publishable" => verdict == "passed" && checks.none? { |c| c["dirty"] } && !inputs.dig("gem", "dirty"),
        "upstream" => upstream(state),
        "inputs" => inputs,
        "checks" => checks,
        "gates" => gates,
        "decisions" => decisions,
        "blockers" => blockers,
        "plan_history" => Array(state["plan"]),
        "outstanding" => outstanding(checks, gates),
        "migrations" => state.dig("results", "intake", "facts", "migrations"),
        "security" => security,
        "exceptions" => exceptions(policy)
      }
    end

    def check(id, result, fingerprint, changed, reason, drifted = [])
      record = { "id" => id, "scope" => SCOPES.fetch(id) }
      return record.merge("status" => "not_applicable", "detail" => reason) if reason
      return record.merge("status" => "pending", "detail" => "not run") unless result

      record.merge!(result.slice("detail", "command", "started_at", "finished_at", "exit_code", "counts", "seed",
                                 "evidence", "inputs_fingerprint", "dirty", "phase"))
      record["finished_at"] ||= result["recorded_at"]
      status = result["status"]
      inputs_changed = result["inputs_fingerprint"] != fingerprint
      stale_inputs = (inputs_changed ? changed : []) + drifted.map { |tree| "work/#{tree}" }
      stale_inputs << result["invalidated_by"] if result["invalidated_by"]
      if (inputs_changed || stale_inputs.any?) && status != "pending"
        record["recorded_status"] = status
        record["stale_inputs"] = stale_inputs
        status = "stale"
      end
      record["status"] = STATUSES.include?(status) ? status : "failed"
      record
    end

    def gates(checks, decisions, fingerprint = nil)
      earlier_ready = true
      GATES.map do |gate|
        status, detail =
          if gate["decision"]
            decision = decisions.reverse.find { |d| d["gate"] == gate["id"] }
            if decision.nil?
              [ "pending", "needs a recorded decision" ]
            elsif decision["inputs_fingerprint"] != fingerprint
              [ "pending", "#{decision['by']} #{decision['decision']} other inputs; the code or trees changed since, so decide again" ]
            else
              [ decision["decision"], "#{decision['by']}: #{decision['note']}" ]
            end
          else
            open = gate["checks"].map { |id| checks[id] }.reject { |c| %w[passed not_applicable].include?(c["status"]) }
            open.empty? ? [ "ready", "all checks passed" ] : [ "not_ready", open.map { |c| "#{c['id']} #{c['status']}" }.join(", ") ]
          end
        ready = %w[ready approved].include?(status)
        if ready && !earlier_ready
          status = "blocked"
          detail = "an earlier gate is not ready"
        end
        earlier_ready &&= %w[ready approved].include?(status)
        { "id" => gate["id"], "title" => gate["title"], "status" => status, "detail" => detail }
      end
    end

    def verdict(checks, blockers)
      return "failed" if blockers.any?
      return "incomplete" if checks.any? { |c| %w[pending blocked stale].include?(c["status"]) }

      "passed"
    end

    def outstanding(checks, gates)
      checks.reject { |c| %w[passed not_applicable].include?(c["status"]) }.map { |c| "#{c['id']}: #{c['status']}" } +
        gates.select { |g| g["status"] == "pending" }.map { |g| "#{g['title']}: needs a decision" }
    end

    # The host suite's required regressions (config/upgrade_policy.yml) and
    # how each ran in the recorded host-specs step.
    def security(policy, result)
      Array(policy.is_a?(Hash) ? policy.dig("suites", "host", "required") : nil).map do |entry|
        counts = result&.dig("facts", "examples", entry["file"])
        { "file" => entry["file"], "reason" => entry["reason"], "status" => regression_status(counts), "counts" => counts }
      end
    end

    def regression_status(counts)
      return "not run" if counts.nil?
      return "failed" if counts["failed"].positive?
      return "no examples passed" if counts["passed"].zero?
      return "has pending examples" if counts["pending"].to_i.positive?

      "passed"
    end

    def migrations_markdown(migrations)
      return "Not recorded: run `intake` with `--from`.\n" if migrations.nil?
      return "None added upstream in this range.\n" if migrations.empty?

      migrations.map { |m| "- `#{m}`\n" }.join
    end

    # Pending host examples the policy allows, with who owns each and when
    # the exception must be reviewed again.
    def exceptions(policy)
      Array(policy.is_a?(Hash) ? policy.dig("suites", "host", "pending_exceptions") : nil).map do |entry|
        entry.slice("file", "description", "reason", "owner").merge("expires" => entry["expires"].to_s)
      end
    end

    def upstream(state)
      target = "v#{state['target']}"
      links = { "release" => "https://github.com/mastodon/mastodon/releases/tag/#{target}" }
      links["compare"] = "https://github.com/mastodon/mastodon/compare/v#{state['from']}...#{target}" if state["from"]
      links
    end

    # Removes credentials from text: URL userinfo, values of secret-named
    # environment variables (also JSON-escaped), and secret-named options.
    def redact(text, env = ENV)
      redacted = text.to_s.gsub(URL_USERINFO, '\1[REDACTED]@').gsub(SECRET_ARGUMENT, '\1[REDACTED]')
      env.each do |name, value|
        next unless name.match?(SECRET_NAME) && value.to_s.length >= 4

        [ value, JSON.generate(value)[1..-2] ].uniq.each { |form| redacted = redacted.gsub(form, "[REDACTED]") }
      end
      redacted
    end

    NOTES_HEADING = "## Reviewer notes"
    NOTES_PLACEHOLDER = "_Add review notes here. bin/upgrade report keeps this section when it rewrites the report._"

    # The reviewer notes section of an existing report, kept on re-render.
    def reviewer_notes(markdown)
      return nil unless markdown

      section = markdown.split(/^(?=#{Regexp.escape(NOTES_HEADING)}$)/).find { |part| part.start_with?(NOTES_HEADING) }
      section&.sub(NOTES_HEADING, "")&.split(/^## /)&.first&.strip
    end

    def markdown(report, notes: nil)
      md = +"# Mastodon #{report['from'] || '?'} to #{report['target']} upgrade report (run #{report['run_id']})\n\n"
      md << "Generated by `bin/upgrade report` from recorded results. Verdict: **#{report['verdict']}**; " \
            "publishable: **#{report['publishable'] ? 'yes' : 'no'}**.\n\n"
      md << "## Intake\n\n"
      md << "- Upstream release: #{report.dig('upstream', 'release')}\n"
      md << "- Upstream changes: #{report.dig('upstream', 'compare')}\n" if report.dig("upstream", "compare")
      md << "- Gem commit: `#{report.dig('inputs', 'gem', 'commit')}`#{' (uncommitted changes)' if report.dig('inputs', 'gem', 'dirty')}\n"
      md << "- Host commit: `#{report.dig('inputs', 'host', 'commit')}`\n" if report.dig("inputs", "host")
      if (pin = report["host_pin"])
        md << "- Host gem: `#{pin['tag']}` locked at `#{pin['revision']}` (commit `#{pin['commit']}`)\n"
      else
        md << "- Tenant baseline unverified.\n"
      end
      if (candidate = report["candidate_check"])
        md << "- Candidate `#{candidate['sha']}`: #{candidate['passed'] ? 'verified locally' : candidate['problem']}\n"
      end
      md << "- Results as of: #{report['as_of'] || 'none yet'}\n\n"
      md << "## Gates\n\n| Gate | Status | Detail |\n| --- | --- | --- |\n"
      report["gates"].each { |g| md << "| #{g['title']} | #{g['status']} | #{cell(g['detail'])} |\n" }
      md << "\n## Checks\n\n| Check | Scope | Status | Counts | Finished | Evidence | Detail |\n| --- | --- | --- | --- | --- | --- | --- |\n"
      report["checks"].each do |c|
        counts = c["counts"]&.then { |n| "#{n['examples']} ex, #{n['failures']} failed, #{n['pending']} pending" }
        status = c["status"] + (c["dirty"] ? " (dirty tree)" : "")
        md << "| #{c['id']} | #{c['scope']} | #{status} | #{counts} | #{c['finished_at']} | #{c['evidence']} | #{cell(c['detail'])} |\n"
      end
      md << "\n## Upstream migrations\n\n"
      md << migrations_markdown(report["migrations"])
      md << "\n## Security coverage\n\nRequired regressions in the host suite (`config/upgrade_policy.yml`):\n\n"
      md << "| Spec | Why | Status | Passed / failed / pending |\n| --- | --- | --- | --- |\n"
      report["security"].each do |r|
        counts = r["counts"]&.then { |c| "#{c['passed']} / #{c['failed']} / #{c['pending']}" }
        md << "| `#{r['file']}` | #{cell(r['reason'])} | #{r['status']} | #{counts} |\n"
      end
      md << "\n## Policy exceptions and owners\n\n"
      md << (report["exceptions"].empty? ? "None.\n" : "| Spec | Example | Owner | Review by |\n| --- | --- | --- | --- |\n")
      report["exceptions"].each do |e|
        md << "| `#{e['file']}` | #{cell(e['description'])} | #{e['owner']} | #{e['expires']} |\n"
      end
      md << "\n## Outstanding\n\n#{list(report['outstanding'] + report['blockers'])}"
      md << "\n## Decisions\n\n"
      md << (report["decisions"].empty? ? "None recorded. Record one with `bin/upgrade decide`.\n" : "")
      report["decisions"].each { |d| md << "- #{d['gate']}: **#{d['decision']}** by #{d['by']} at #{d['at']}: #{d['note']}\n" }
      md << "\n#{NOTES_HEADING}\n\n#{notes.to_s.empty? ? NOTES_PLACEHOLDER : notes}\n"
    end

    # A Markdown table cell: backslashes and pipes are escaped (backslashes
    # first, so an escape in the text can't swallow the pipe's), and line
    # breaks become spaces.
    def cell(text) = redact(text.to_s).gsub(/[\\|]/) { |char| "\\#{char}" }.tr("\n", " ")

    def list(items) = items.empty? ? "Nothing outstanding.\n" : items.map { |i| "- #{redact(i)}\n" }.join
  end
end
