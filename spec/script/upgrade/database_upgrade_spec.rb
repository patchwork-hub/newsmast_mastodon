# frozen_string_literal: true

require "json"
require "stringio"
require "tmpdir"
require_relative "../../../script/ci/check_database_upgrade"

RSpec.describe DatabaseUpgrade do
  let(:from) { { "mastodon_version" => "4.6.10", "gem_version" => "4.6.10.0", "gem_revision" => "abc123", "gem_commit" => "a" * 40 } }
  let(:to) { { "mastodon_version" => "4.7.7", "gem_version" => "4.7.7.0", "gem_commit" => "b" * 40 } }
  let(:use) { { "gem_commit" => "b" * 40, "checks" => DatabaseUpgrade::USES.keys.map { |id| { "id" => id, "status" => "passed" } } } }
  let(:old_file) { file("20250101000000", "create_things") }
  let(:pre_file) { file("20260101000000", "add_column_to_things") }
  let(:post_file) { file("20260102000000", "clean_up_things", post: true, source: "gem") }
  let(:files) { [ old_file, pre_file, post_file ] }
  let(:snapshots) do
    {
      "before" => snapshot(from, files: [ old_file ], recorded: [ old_file ]),
      "pre_deployment" => snapshot(to, files: files, recorded: [ old_file, pre_file ]),
      "after" => snapshot(to, files: files, recorded: files),
      "fresh" => snapshot(to, files: files, recorded: files, records: {})
    }
  end

  def file(version, name, post: false, source: "host")
    { "version" => version, "name" => name, "source" => source, "post_deployment" => post }
  end

  # Built through JSON, so no two snapshots share an object.
  def snapshot(versions, files:, recorded:, records: nil)
    tables = DatabaseUpgrade::SEEDED_TABLES
    records ||= tables.to_h { |table| [ "#{table}/1", { "name" => "x", "account_id" => "7" } ] }
    JSON.parse(JSON.generate(versions.merge(
      "format" => 1, "role" => "mastodon",
      "migrations" => { "recorded" => recorded.map { |f| f["version"] }, "files" => files },
      "relations" => (tables + [ "schema_migrations" ]).to_h { |t| [ t, { "kind" => "table", "owner" => "mastodon", "populated" => true, "rows" => 3 } ] },
      "columns" => { "statuses" => { "id" => "bigint NOT NULL nextval", "text" => "text NOT NULL" } },
      "indexes" => { "index_statuses_on_uri" => { "definition" => "CREATE UNIQUE INDEX ...", "valid" => true } },
      "foreign_keys" => { "statuses.fk_rails_1" => { "definition" => "FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE", "orphans" => 0 } },
      "records" => records
    )))
  end

  def check(**options)
    described_class.check(snapshots: snapshots, use: use, expect: { from: from, to: to }, **options)
  end

  # The finding keys, without their messages.
  def keys = check.errors.map { |error| error[/\[([^\]]+)\]/, 1] }

  it "passes an intact upgrade and lists what ran in each stage" do
    result = check(roles: %w[deployed:production])

    expect(result.errors).to eq([])
    expect(result.notices).to eq([])
    expect(result.summary).to include("verdict" => "passed", "seeded_records" => DatabaseUpgrade::SEEDED_TABLES.size)
    expect(result.summary["migrations_run"]).to eq(
      "pre_deployment" => [ "20260101000000_add_column_to_things (host)" ],
      "post_deployment" => [ "20260102000000_clean_up_things (gem)" ]
    )
  end

  it "says so when no migration ran" do
    snapshots.each_value { |s| s["migrations"] = { "recorded" => [ old_file["version"] ], "files" => [ old_file ] } }

    result = check
    expect(result).to be_ok
    expect(result.notices).to include(a_string_including("No migration ran"))
  end

  # Each entry damages one thing. Only its own finding may appear.
  {
    "lost rows" => [ ->(s) { s["after"]["relations"]["follows"]["rows"] = 2 }, %w[rows:follows] ],
    "rows lost before the post-deployment migrations" => [ ->(s) { s["pre_deployment"]["relations"]["follows"]["rows"] = 2 }, %w[rows:follows] ],
    "a seeded row that is gone" => [ ->(s) { s["after"]["records"]["statuses/1"] = nil }, %w[record:statuses] ],
    "a changed association" => [ ->(s) { s["after"]["records"]["statuses/1"]["account_id"] = "8" }, %w[record:statuses.account_id] ],
    "a dropped column that held data" => [ ->(s) { s["after"]["records"]["statuses/1"].delete("name") }, %w[record:statuses.name] ],
    "wrong ownership" => [ ->(s) { s["after"]["relations"]["statuses"]["owner"] = "postgres" }, %w[owner:after:statuses] ],
    "a pending post-deployment migration" => [ ->(s) { s["after"]["migrations"]["recorded"].pop }, %w[pending:after:20260102000000] ],
    "a pre-deployment migration that did not run in its stage" => [
      ->(s) { s["pre_deployment"]["migrations"]["recorded"].pop }, %w[pending:pre_deployment:20260101000000]
    ],
    "a recorded migration without a file" => [ ->(s) { s["after"]["migrations"]["recorded"] << "20270101000000" }, %w[no-file:20270101000000] ],
    "an unfinished previous database" => [
      ->(s) { s["before"]["migrations"]["files"] << { "version" => "20250102000000", "name" => "late", "source" => "gem" } }, %w[pending:before:20250102000000]
    ],
    "an invalid index" => [ ->(s) { s["after"]["indexes"]["index_statuses_on_uri"]["valid"] = false }, %w[invalid:after:index_statuses_on_uri] ],
    "an unpopulated materialized view" => [ ->(s) { s["after"]["relations"]["statuses"]["populated"] = false }, %w[populated:after:statuses] ],
    "orphaned rows" => [ ->(s) { s["after"]["foreign_keys"]["statuses.fk_rails_1"]["orphans"] = 2 }, %w[orphans:after:statuses.fk_rails_1] ],
    "a missing foreign key" => [ ->(s) { s["after"]["foreign_keys"].clear }, %w[foreign_key:statuses.account_id] ],
    "a foreign key that does something else" => [
      ->(s) { s["after"]["foreign_keys"]["statuses.fk_rails_1"]["definition"] = "FOREIGN KEY (account_id) REFERENCES accounts(id)" }, %w[foreign_key:statuses.account_id]
    ],
    "a duplicate foreign key" => [
      ->(s) { s["after"]["foreign_keys"]["statuses.fk_rails_2"] = s["after"]["foreign_keys"]["statuses.fk_rails_1"].dup }, %w[foreign_key:statuses.account_id]
    ],
    "a missing index" => [ ->(s) { s["after"]["indexes"].clear }, %w[index:index_statuses_on_uri] ],
    "a column of another type" => [ ->(s) { s["after"]["columns"]["statuses"]["text"] = "character varying NULL" }, %w[column:statuses.text] ],
    "a leftover table" => [
      ->(s) { s["after"]["relations"]["tmp_things"] = { "kind" => "table", "owner" => "mastodon", "populated" => true, "rows" => 0 } }, %w[relation:tmp_things]
    ],
    "a table the seed no longer covers" => [ ->(s) { s["before"]["records"].delete("server_settings/1") }, %w[seed:server_settings] ],
    "another gem revision than the release's" => [ ->(s) { s["before"]["gem_revision"] = nil }, %w[identity:before:gem_revision] ],
    "a candidate that booted another version" => [ ->(s) { s["after"]["mastodon_version"] = "4.7.6" }, %w[identity:after:mastodon_version] ]
  }.each do |name, (damage, expected)|
    it "fails on #{name}, and only on that" do
      damage.call(snapshots)

      expect(keys).to eq(expected)
    end
  end

  it "fails when the upgrade starts or ends at another commit, also for the same version" do
    snapshots["before"]["gem_commit"] = "d" * 40
    %w[pre_deployment after fresh].each { |phase| snapshots[phase]["gem_commit"] = nil }
    expect(keys).to eq(%w[identity:before:gem_commit identity:pre_deployment:gem_commit identity:after:gem_commit identity:fresh:gem_commit])
  end

  it "fails when both sides are the same commit, which rehearses nothing" do
    to["gem_commit"] = from["gem_commit"]
    use["gem_commit"] = from["gem_commit"]
    snapshots.each_value { |snapshot| snapshot["gem_commit"] = from["gem_commit"] }
    expect(keys).to eq(%w[identity:same-commit])
  end

  # Before a release that has the table there is nothing to seed.
  it "needs seeded rows of a newer table only from a release that has it" do
    snapshots["before"]["relations"]["patchwork_account_owners"] = { "kind" => "table", "owner" => "mastodon", "populated" => true, "rows" => 0 }
    %w[pre_deployment after fresh].each { |phase| snapshots[phase]["relations"]["patchwork_account_owners"] = snapshots["before"]["relations"]["patchwork_account_owners"].dup }
    expect(keys).to eq(%w[seed:patchwork_account_owners])
  end

  it "seeds every table that a migration of the gem creates" do
    created = Dir[File.expand_path("../../../db/migrate/*.rb", __dir__)].flat_map { |path| File.read(path).scan(/create_table :(\w+)/).flatten }.uniq
    expect(created).to include("patchwork_account_owners")
    expect(created - described_class::SEEDED_TABLES - described_class::SEEDED_WHEN_PRESENT).to be_empty
  end

  describe "the use of the upgraded data" do
    it "fails on a check that failed or didn't run" do
      use["checks"].first.merge!("status" => "failed", "detail" => "KeyError")
      last = use["checks"].pop["id"]
      expect(check.errors).to contain_exactly(/failed: KeyError.*\[use:#{use['checks'].first['id']}\]/, /did not run.*\[use:#{last}\]/)
    end

    it "fails without a result, or with one of another commit" do
      expect(check(use: nil).errors).to contain_exactly(/upgraded data was not used/)
      use["gem_commit"] = "d" * 40
      expect(keys).to eq(%w[use:gem_commit])
    end

    it "has the same checks as the script that runs them" do
      source = File.read(File.expand_path("../../../script/upgrade/use_upgraded_data.rb", __dir__))
      expect(source.scan(/^\s*check\.call\("(\w+)"\)/).flatten).to match_array(described_class::USES.keys)
    end
  end

  it "says which start it was, and claims nothing about a deployment unless it was one" do
    expect(check(roles: %w[same_mastodon]).summary).to include("starting_point" => %w[same_mastodon], "deployments" => [])
    expect(check(roles: %w[same_mastodon]).notices).to include(/says nothing about a deployment/)
    deployed = check(roles: %w[same_mastodon deployed:production])
    expect(deployed.summary["deployments"]).to eq(%w[production])
    expect(deployed.notices).to be_empty

    snapshots["after"]["relations"]["follows"]["rows"] = 2
    expect(check(roles: %w[deployed:production]).summary).to include("verdict" => "failed", "deployments" => [])
  end

  it "ignores the generated name of a foreign key, which a renamed table keeps" do
    keys = snapshots["after"]["foreign_keys"]
    keys["statuses.fk_rails_9"] = keys.delete("statuses.fk_rails_1")
    expect(check).to be_ok
  end

  it "fails on migrations that share a version or a name" do
    %w[pre_deployment after fresh].each { |phase| snapshots[phase]["migrations"]["files"] << file(pre_file["version"], "other") }
    expect(keys).to eq(%w[duplicate:20260101000000])
  end

  it "fails on a migration record that the upgrade removed" do
    snapshots["after"]["migrations"]["recorded"].delete(old_file["version"])
    expect(keys).to contain_exactly("pending:after:20250101000000", "lost:20250101000000")
  end

  it "fails when any snapshot is missing or incomplete" do
    described_class::PHASES.each do |phase|
      whole = snapshots[phase]
      [ nil, [], whole.except("records"), whole.merge("format" => 2) ].each do |bad|
        snapshots[phase] = bad
        expect(check.errors).to contain_exactly(a_string_including("The #{phase} snapshot is"))
      end
      snapshots[phase] = whole
    end
  end

  describe "allowed changes" do
    let(:entry) { { "key" => "rows:follows", "reason" => "Duplicates removed.", "owner" => "@team", "expires" => Date.new(2027, 1, 1) } }

    before { snapshots["after"]["relations"]["follows"]["rows"] = 2 }

    it "excuse a reviewed change until they expire" do
      allowed = check(allowed: [ entry ], today: Date.new(2027, 1, 1))
      expect(allowed).to be_ok
      expect(allowed.notices).to include(a_string_including("Duplicates removed."))

      expect(check(allowed: [ entry ], today: Date.new(2027, 1, 2)).errors).to contain_exactly(a_string_including("expired"))
    end

    it "must be complete and can't cover migrations, owners, orphans or wildcards" do
      load = ->(item) { described_class.load_policy("database_upgrade" => { "allowed_changes" => [ item ] }) }

      expect(load.call(entry)).to eq([ entry ])
      %w[reason owner expires key].each { |field| expect { load.call(entry.except(field)) }.to raise_error(described_class::PolicyError) }
      %w[pending:after:1 owner:after:statuses orphans:after:x lost:1 identity:after:gem_version rows:* rows].each do |key|
        expect { load.call(entry.merge("key" => key)) }.to raise_error(described_class::PolicyError, /can't be allowed/)
      end
    end

    it "accepts the repository's policy file" do
      policy = YAML.safe_load_file(File.expand_path("../../../config/upgrade_policy.yml", __dir__), permitted_classes: [ Date ])
      expect { described_class.load_policy(policy) }.not_to raise_error
    end
  end

  describe CheckDatabaseUpgrade do
    around { |example| Dir.mktmpdir { |dir| @dir = dir; example.run } }

    def run(*extra, env: {})
      out = StringIO.new
      code = described_class.run(
        [ "--dir", @dir, "--from-mastodon", "4.6.10", "--from-gem", "4.6.10.0", "--from-revision", "abc123",
          "--to-mastodon", "4.7.7", "--to-gem", "4.7.7.0", "--from-commit", "a" * 40, "--to-commit", "b" * 40, "--roles", "same_mastodon", *extra ], env: env, out: out
      )
      [ code, out.string ]
    end

    before { snapshots.merge("use" => use).each { |phase, data| File.write(File.join(@dir, "#{phase}.json"), JSON.generate(data)) } }

    it "passes an intact upgrade" do
      expect(run).to match([ 0, a_string_including("intact", "1 pre-deployment and 1 post-deployment migrations ran") ])
    end

    it "fails when a step left no snapshot, and keeps redacted diagnostics" do
      FileUtils.rm(File.join(@dir, "after.json"))
      File.write(File.join(@dir, "post-deployment.log"), "failed on postgres://mastodon:hunter22@localhost with hunter22")
      evidence = File.join(@dir, "checked")

      code, output = run("--evidence-dir", evidence, env: { "DB_PASS" => "hunter22" })

      expect(code).to eq(1)
      expect(output).to include("::error::The after snapshot is missing", "NOT intact")
      expect(JSON.parse(File.read(File.join(evidence, "summary.json")))["verdict"]).to eq("failed")
      expect(File.read(File.join(evidence, "post-deployment.log"))).to eq("failed on postgres://[REDACTED]@localhost with [REDACTED]")
    end

    it "treats an incomplete invocation as an error, not as a pass" do
      out = StringIO.new
      expect(described_class.run([ "--dir", @dir ], env: {}, out: out)).to eq(2)
      expect(out.string).to include("--from-mastodon", "--from-commit", "--to-commit", "--roles")
    end
  end
end
