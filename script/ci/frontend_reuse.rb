# frozen_string_literal: true

# Checks .github/actions/test-frontend in real Mastodon checkouts, for
# .github/workflows/frontend-reuse.yml. Standard library only.
#
#   ruby script/ci/frontend_reuse.rb compare BUILT REUSED  the two hosts have the same assets, and Vite didn't run in REUSED
#   ruby script/ci/frontend_reuse.rb incomplete HOST       a build without one of Vite's manifests is refused
#   ruby script/ci/frontend_reuse.rb inputs HOST           the key changes with every kind of frontend file
#
# `incomplete` and `inputs` put back what they change.
#
# Exit status: 0 passed, 1 failed, 2 invalid invocation.

require "digest"
require "fileutils"
require "open3"
require "yaml"

module FrontendReuse
  ACTION = File.expand_path("../../.github/actions/test-frontend", __dir__)
  PACKS = "public/packs"
  # Made by Rails, again in every job.
  ASSETS = "public/assets"
  ERROR_PAGE = "#{ASSETS}/500.html".freeze
  MANIFESTS = %w[manifest manifest-assets].map { |name| "#{PACKS}/.vite/#{name}.json" }.freeze
  # One file of Mastodon, one that this gem installs, a new one, and what
  # decides how they are built.
  INPUTS = %w[
    app/javascript/entrypoints/application.ts
    app/javascript/mastodon/features/compose/components/federated_dropdown.jsx
    app/javascript/mastodon/a_new_file.ts
    config/themes.yml
    yarn.lock
    vite.config.mts
  ].freeze

  module_function

  def run(argv, out: $stdout)
    command, *hosts = argv
    errors =
      case [ command, hosts.size ]
      when [ "compare", 2 ] then compare(*hosts)
      when [ "incomplete", 1 ] then incomplete(*hosts)
      when [ "inputs", 1 ] then inputs(*hosts)
      else
        out.puts "::error::Usage: frontend_reuse.rb compare BUILT REUSED | incomplete HOST | inputs HOST"
        return 2
      end
    errors.each { |error| out.puts "::error::#{error}" }
    out.puts "#{command}: passed" if errors.empty?
    errors.empty? ? 0 : 1
  end

  def compare(built, reused)
    errors = [ built, reused ].flat_map do |host|
      [ *MANIFESTS, ERROR_PAGE ].reject { |path| File.size?(File.join(host, path)) }.map { |path| "#{host} has no #{path}" }
    end
    errors << "#{reused} has node_modules, so it isn't a host that only got the saved build" if File.exist?(File.join(reused, "node_modules"))
    [ PACKS, ASSETS ].each do |folder|
      before, after = [ built, reused ].map { |host| digests(File.join(host, folder)) }
      errors << "#{built} has no files in #{folder}" if before.empty?
      changed = (before.keys | after.keys).reject { |path| before[path] == after[path] }
      errors << "#{folder} differs in #{changed.size} files: #{changed.sort.first(5).join(', ')}" if changed.any?
    end
    errors
  end

  def incomplete(host)
    MANIFESTS.flat_map do |path|
      file = File.join(host, path)
      next [ "#{host} has no #{path} to take away" ] unless File.file?(file)

      begin
        FileUtils.mv(file, "#{file}.away")
        output, status = reuse(host)
      ensure
        FileUtils.mv("#{file}.away", file)
      end
      next [ "A build without #{path} was reused" ] if status.success?

      output.include?("The reused frontend build has no #{path}") ? [] : [ "A build without #{path} failed for another reason: #{output.lines.last(5).join.strip}" ]
    end
  end

  def inputs(host)
    before = key(host)
    errors = INPUTS.filter_map do |path|
      changed = with_change(File.join(host, path)) { key(host) }
      "A change to #{path} doesn't change the key" if changed == before
    end
    errors << "The key isn't the same again after the changes were undone" unless key(host) == before
    errors
  end

  # The step of the action itself, so that this can't test another command.
  def reuse(host)
    step = YAML.safe_load_file(File.join(ACTION, "action.yml")).dig("runs", "steps").find { |entry| entry["run"].to_s.include?("reuse_build") }
    Open3.capture2e({ "GITHUB_ACTION_PATH" => ACTION }, "bash", "-eo", "pipefail", "-c", step.fetch("run"), chdir: host)
  end

  def key(host)
    output, error, status = Open3.capture3(File.join(ACTION, "build_key.sh"), host)
    raise "build_key.sh failed: #{error}" unless status.success?

    output
  end

  def with_change(file)
    original = File.binread(file) if File.exist?(file)
    File.binwrite(file, "#{original}\n")
    yield
  ensure
    original ? File.binwrite(file, original) : FileUtils.rm_f(file)
  end

  def digests(folder)
    Dir.glob("**/*", File::FNM_DOTMATCH, base: folder).select { |path| File.file?(File.join(folder, path)) }
       .to_h { |path| [ path, Digest::SHA256.file(File.join(folder, path)).hexdigest ] }
  end
end

exit FrontendReuse.run(ARGV) if $PROGRAM_NAME == __FILE__
