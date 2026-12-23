# frozen_string_literal: true

require "date"

# Decides whether a database upgraded from the previous release is intact, from
# snapshots taken by script/upgrade/database_snapshot.rb:
#
# - before: the previous release, seeded.
# - pre_deployment: the candidate, after the pre-deployment migrations only.
# - after: the candidate, after every migration.
# - fresh: a new database built by the candidate.
#
# and from what script/upgrade/use_upgraded_data.rb could do with the data.
#
# Pure logic: script/ci/check_database_upgrade.rb reads the files.
module DatabaseUpgrade
  PHASES = %w[before pre_deployment after fresh].freeze
  SECTIONS = %w[migrations relations columns indexes foreign_keys records].freeze

  # Tables that must hold seeded rows, so that a seed script that stopped
  # creating something can't make the job pass on less.
  SEEDED_TABLES = %w[
    user_roles accounts users statuses follows favourites bookmarks media_attachments
    patchwork_drafted_statuses patchwork_settings patchwork_notification_tokens patchwork_status_reactions server_settings
  ].freeze

  # Tables that a release may not have yet. One that has them must have rows.
  SEEDED_WHEN_PRESENT = %w[patchwork_account_owners].freeze

  # What script/upgrade/use_upgraded_data.rb does with the upgraded database.
  USES = {
    "existing_data" => "showing the existing accounts, posts and draft",
    "accounts_without_owner" => "showing an existing account that has no owner record",
    "owner_for_existing_account" => "adding an owner to an existing account",
    "registration_with_owner" => "registering a brand account with its owner",
    "registration_without_owner" => "registering an account without an owner"
  }.freeze

  # Rails' own tables: their rows aren't data.
  INTERNAL_TABLES = %w[schema_migrations ar_internal_metadata].freeze

  # What config/upgrade_policy.yml (database_upgrade.allowed_changes) may
  # excuse: a reviewed, intended change to data or shape. Pending migrations,
  # wrong owners, orphans and missing evidence never qualify.
  EXCUSABLE = %w[rows record relation column index foreign_key].freeze

  class PolicyError < StandardError; end

  Finding = Struct.new(:key, :message)
  Result = Struct.new(:errors, :notices, :summary) do
    def ok? = errors.empty?
  end

  module_function

  # snapshots: { phase => parsed JSON or nil }. expect: { from: {...}, to: {...} }
  # with "mastodon_version", "gem_version" and optionally "gem_revision" and
  # "gem_commit". use: the parsed result of use_upgraded_data.rb. roles: why the
  # upgrade started there, from script/upgrade/starting_points.rb.
  # allowed: from .load_policy.
  def check(snapshots:, expect:, use:, roles: [], allowed: [], today: Date.today)
    findings = PHASES.flat_map { |phase| usable(phase, snapshots[phase]) }
    return Result.new(findings.map(&:message), [], { "verdict" => "failed", "starting_point" => roles, "deployments" => [] }) if findings.any?

    before, pre, after, fresh = snapshots.values_at(*PHASES)
    findings = PHASES.flat_map { |phase| identity(phase, snapshots[phase], expect.fetch(phase == "before" ? :from : :to)) }
    findings += commits(expect) + used(use, expect.fetch(:to)) + seed(before)
    findings += migrations(before, pre, after, fresh)
    { "pre_deployment" => pre, "after" => after }.each { |phase, snapshot| findings += data(phase, before, snapshot) }
    PHASES.each { |phase| findings += health(phase, snapshots[phase]) }
    findings += shape(after, fresh)

    errors, notices = apply_policy(findings.uniq, allowed, today)
    summary = summarize(before, pre, after)
    notices << "No migration ran: #{expect[:from]['mastodon_version']} and #{expect[:to]['mastodon_version']} have the same schema." if summary["migrations_run"].values.all?(&:empty?)
    deployments = roles.filter_map { |role| role[/\Adeployed:(.+)\z/, 1] }
    notices << "No confirmed deployment runs the release this upgrade started from, so it says nothing about a deployment." if deployments.empty?
    Result.new(errors, notices, summary.merge("verdict" => errors.empty? ? "passed" : "failed", "starting_point" => roles, "deployments" => errors.empty? ? deployments : []))
  end

  # Validates database_upgrade.allowed_changes in config/upgrade_policy.yml.
  def load_policy(data)
    section = data.is_a?(Hash) ? data["database_upgrade"] : nil
    return [] if section.nil?
    raise PolicyError, "database_upgrade must be a mapping" unless section.is_a?(Hash)

    entries = Array(section["allowed_changes"])
    entries.each do |entry|
      blank = %w[key reason owner].reject { |field| entry.is_a?(Hash) && !entry[field].to_s.strip.empty? }
      raise PolicyError, "database_upgrade: an allowed change needs a #{blank.join(', ')}" if blank.any?
      raise PolicyError, "database_upgrade: #{entry['key']} needs an expires date" unless entry["expires"].is_a?(Date)
      unless entry["key"].match?(/\A(?:#{EXCUSABLE.join('|')}):[^*\s]+\z/)
        raise PolicyError, "database_upgrade: #{entry['key']} can't be allowed; only #{EXCUSABLE.join(', ')} changes can"
      end
    end
    entries
  end

  def usable(phase, snapshot)
    return [ Finding.new("snapshot:#{phase}", "The #{phase} snapshot is missing or unreadable, so that version did not boot or its step did not finish.") ] unless snapshot.is_a?(Hash)

    missing = SECTIONS.reject { |section| snapshot[section].is_a?(Hash) }
    return [] if snapshot["format"] == 1 && missing.empty? && snapshot["migrations"].values_at("recorded", "files").all?(Array)

    [ Finding.new("snapshot:#{phase}", "The #{phase} snapshot is incomplete or in another format.") ]
  end

  def identity(phase, snapshot, expected)
    expected.compact.filter_map do |field, value|
      next if snapshot[field] == value

      Finding.new("identity:#{phase}:#{field}", "The #{phase} snapshot has #{field} #{snapshot[field].inspect}, not #{value}.")
    end
  end

  # The versions can be equal: a branch keeps the last release's version until
  # the next release.
  def commits(expect)
    from, to = expect.values_at(:from, :to).map { |side| side["gem_commit"] }
    return [] if from.nil? || from != to

    [ Finding.new("identity:same-commit", "The upgrade starts and ends at commit #{from}, so nothing was rehearsed.") ]
  end

  def used(use, expected)
    return [ Finding.new("use:missing", "The upgraded data was not used: use_upgraded_data.rb left no readable result.") ] unless use.is_a?(Hash) && use["checks"].is_a?(Array)

    findings = []
    findings << Finding.new("use:gem_commit", "The upgraded data was used with commit #{use['gem_commit'].inspect}, not #{expected['gem_commit']}.") if use["gem_commit"] != expected["gem_commit"]
    results = use["checks"].grep(Hash).to_h { |check| [ check["id"], check ] }
    USES.each do |id, description|
      result = results[id]
      next if result && result["status"] == "passed"

      findings << Finding.new("use:#{id}", "After the upgrade, #{description} #{result ? "failed: #{result['detail']}" : 'did not run'}.")
    end
    findings
  end

  def seed(before)
    present = before["records"].compact.keys.map { |key| key.split("/").first }
    (SEEDED_TABLES + (SEEDED_WHEN_PRESENT & before["relations"].keys) - present).map { |table| Finding.new("seed:#{table}", "No seeded row in #{table} before the upgrade.") }
  end

  def migrations(before, pre, after, fresh)
    findings = []
    { "before" => before, "after" => after, "fresh" => fresh }.each do |phase, snapshot|
      pending(snapshot).each { |file| findings << Finding.new("pending:#{phase}:#{file['version']}", "Migration #{label(file)} is still pending in the #{phase} database.") }
    end
    pending(pre).reject { |file| file["post_deployment"] }.each do |file|
      findings << Finding.new("pending:pre_deployment:#{file['version']}", "Pre-deployment migration #{label(file)} did not run before the candidate was deployed.")
    end

    (recorded(before) - recorded(after)).each { |version| findings << Finding.new("lost:#{version}", "Migration #{version} was recorded before the upgrade but not after.") }
    (recorded(after) - versions(after)).each { |version| findings << Finding.new("no-file:#{version}", "Migration #{version} is recorded but the candidate has no file for it.") }

    %w[version name].each do |field|
      after["migrations"]["files"].group_by { |file| file[field] }.each do |value, files|
        next if files.one?

        findings << Finding.new("duplicate:#{value}", "Migrations share the #{field} #{value}: #{files.map { |file| label(file) }.join(', ')}.")
      end
    end
    findings
  end

  def data(phase, before, snapshot)
    findings = []
    before["records"].each do |key, values|
      next if values.nil?

      table = key.split("/").first
      current = snapshot["records"][key]
      if current.nil?
        findings << Finding.new("record:#{table}", "Seeded row #{key} is gone in the #{phase} database.")
        next
      end
      values.each do |column, value|
        next if current.key?(column) && current[column] == value

        change = current.key?(column) ? "changed from #{value.inspect} to #{current[column].inspect}" : "lost its column"
        findings << Finding.new("record:#{table}.#{column}", "Seeded row #{key}: #{column} #{change} in the #{phase} database.")
      end
    end

    before["relations"].each do |name, relation|
      next if INTERNAL_TABLES.include?(name) || relation["rows"].nil?

      rows = snapshot.dig("relations", name, "rows")
      next if rows && rows >= relation["rows"]
      next if rows.nil? && relation["rows"].zero?

      findings << Finding.new("rows:#{name}", "#{name} had #{relation['rows']} rows and has #{rows || 'none (it is gone)'} in the #{phase} database.")
    end
    findings
  end

  # Owners, orphans, invalid indexes and unpopulated views.
  def health(phase, snapshot)
    findings = []
    snapshot["relations"].each do |name, relation|
      if relation["owner"] != snapshot["role"]
        findings << Finding.new("owner:#{phase}:#{name}", "#{name} is owned by #{relation['owner']}, not by the migrating role #{snapshot['role']}, in the #{phase} database.")
      end
      findings << Finding.new("populated:#{phase}:#{name}", "Materialized view #{name} is not populated in the #{phase} database.") unless relation["populated"]
    end
    snapshot["indexes"].each do |name, index|
      findings << Finding.new("invalid:#{phase}:#{name}", "Index #{name} is invalid in the #{phase} database.") unless index["valid"]
    end
    snapshot["foreign_keys"].each do |name, key|
      findings << Finding.new("orphans:#{phase}:#{name}", "#{key['orphans']} rows break foreign key #{name} in the #{phase} database.") unless key["orphans"].zero?
    end
    findings
  end

  # An upgraded database must have the same shape as a new one.
  def shape(after, fresh)
    flat = lambda do |snapshot|
      {
        "relation" => snapshot["relations"].transform_values { |relation| relation["kind"] },
        "column" => snapshot["columns"].flat_map { |table, columns| columns.map { |name, type| [ "#{table}.#{name}", type ] } }.to_h,
        "index" => snapshot["indexes"].transform_values { |index| index["definition"] },
        "foreign_key" => foreign_key_shapes(snapshot)
      }
    end
    upgraded = flat.call(after)
    flat.call(fresh).flat_map do |type, expected|
      actual = upgraded.fetch(type)
      (expected.keys | actual.keys).sort.filter_map do |name|
        next if expected[name] == actual[name]

        Finding.new("#{type}:#{name}", "#{type.tr('_', ' ').capitalize} #{name} is #{actual[name] || 'missing'} after the upgrade, but #{expected[name] || 'missing'} in a fresh installation.")
      end
    end
  end

  # { "table.column" => definition }, without the constraint names. Rails
  # derives a name from the table's name at the time, so a table built under a
  # temporary name and renamed (as Mastodon's ConvertMaterializedViewsToTables
  # does) keeps other names than a new installation has.
  def foreign_key_shapes(snapshot)
    keys = snapshot["foreign_keys"].map do |name, key|
      columns = key["definition"][/\AFOREIGN KEY \(([^)]+)\)/, 1].to_s.delete(" ")
      [ "#{name.split('.').first}.#{columns}", key["definition"] ]
    end
    keys.group_by(&:first).transform_values { |group| group.map(&:last).sort.join("; ") }
  end

  def apply_policy(findings, allowed, today)
    errors = []
    notices = []
    findings.each do |finding|
      entry = allowed.find { |item| item["key"] == finding.key }
      if entry.nil?
        errors << "#{finding.message} [#{finding.key}]"
      elsif entry["expires"] < today
        errors << "#{finding.message} [#{finding.key}] Its exception expired on #{entry['expires']}."
      else
        notices << "Allowed until #{entry['expires']} (#{entry['owner']}): #{finding.message} #{entry['reason']}"
      end
    end
    [ errors, notices ]
  end

  def summarize(before, pre, after)
    run = ->(from, to) { after["migrations"]["files"].select { |file| (recorded(to) - recorded(from)).include?(file["version"]) }.map { |file| label(file) } }
    {
      "versions" => { "before" => before, "after" => after }.transform_values { |s| s.slice("mastodon_version", "gem_version", "gem_revision", "gem_commit", "postgres_version") },
      "migrations_run" => { "pre_deployment" => run.call(before, pre), "post_deployment" => run.call(pre, after) },
      "seeded_records" => before["records"].size,
      "tables_compared" => before["relations"].size
    }
  end

  def recorded(snapshot) = snapshot["migrations"]["recorded"]
  def versions(snapshot) = snapshot["migrations"]["files"].map { |file| file["version"] }
  def pending(snapshot) = snapshot["migrations"]["files"].reject { |file| recorded(snapshot).include?(file["version"]) }
  def label(file) = "#{file['version']}_#{file['name']} (#{file['source']})"
end
