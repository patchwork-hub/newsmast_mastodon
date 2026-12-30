# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "tmpdir"
require_relative "../../../script/upgrade/cli"

RSpec.describe NewsmastUpgrade::ShellRunner do
  let(:runner) { described_class.new(File.expand_path("../../..", __dir__)) }

  def git(repo, *args)
    out, err, status = Open3.capture3("git", "-C", repo, "-c", "user.name=spec", "-c", "user.email=spec@example.test",
                                      "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?

    out
  end

  around do |example|
    Dir.mktmpdir do |work|
      @work = work
      example.run
    end
  end

  def facts(step, from: "4.7.7") = runner.send(:step_facts, @work, step, { "from" => from, "target" => "4.7.8" })

  it "records the migrations upstream added between the tags" do
    pristine = File.join(@work, "pristine")
    FileUtils.mkdir_p(File.join(pristine, "db/migrate"))
    git(pristine, "init", "-q")
    File.write(File.join(pristine, "db/migrate/1_old.rb"), "")
    git(pristine, "add", "-A")
    git(pristine, "commit", "-qm", "4.7.7")
    git(pristine, "tag", "v4.7.7")
    FileUtils.mkdir_p(File.join(pristine, "db/post_migrate"))
    File.write(File.join(pristine, "db/migrate/2_new.rb"), "")
    File.write(File.join(pristine, "db/post_migrate/3_cleanup.rb"), "")
    File.write(File.join(pristine, "db/migrate/1_old.rb"), "# changed\n")
    git(pristine, "add", "-A")
    git(pristine, "commit", "-qm", "4.7.8")
    git(pristine, "tag", "v4.7.8")

    expect(facts("intake")).to eq("migrations" => %w[db/migrate/2_new.rb db/post_migrate/3_cleanup.rb])
    expect(facts("intake", from: nil)).to be_nil
  end

  it "counts how the policy's required regressions ran in the host suite" do
    FileUtils.mkdir_p(File.join(@work, "logs"))
    examples = [
      { "file_path" => "./spec/integration/upstream_security_spec.rb", "status" => "passed" },
      { "file_path" => "./spec/integration/upstream_security_spec.rb", "status" => "pending" },
      { "file_path" => "./spec/other_spec.rb", "status" => "failed" }
    ]
    File.write(File.join(@work, "logs/host-specs.json"), JSON.generate("examples" => examples))
    expect(facts("host-specs")).to eq(
      "examples" => { "spec/integration/upstream_security_spec.rb" => { "passed" => 1, "failed" => 0, "pending" => 1 } }
    )
  end

  it "records nothing for other steps, or without a host report" do
    expect(facts("host-boot")).to be_nil
    expect(facts("host-specs")).to be_nil
  end
end
