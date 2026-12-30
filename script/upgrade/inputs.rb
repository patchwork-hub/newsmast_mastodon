# frozen_string_literal: true

require "digest"
require "json"
require "open3"
require "uri"

module NewsmastUpgrade
  # What a check result depends on. A recorded result whose inputs no longer
  # match the current ones is stale. Never records credentials or connection
  # strings: services are kept as host and port only.
  module Inputs
    POLICY_FILES = %w[config/upgrade_policy.yml config/override_baselines.yml config/method_baselines.yml].freeze

    module_function

    def collect(gem_root:, host_root: nil, env: ENV)
      inputs = {
        "gem" => tree(gem_root, lockfiles: %w[Gemfile.lock]),
        "policy_sha256" => digest_files(gem_root, POLICY_FILES),
        "runtimes" => runtimes,
        "services" => services(env)
      }
      inputs["host"] = tree(host_root, lockfiles: %w[Gemfile.lock yarn.lock]) if host_root && File.directory?(host_root)
      inputs
    end

    # One hash over the inputs, for comparing a result with the current state.
    def fingerprint(inputs)
      Digest::SHA256.hexdigest(JSON.generate(canonical(inputs)))
    end

    # Names of the inputs that differ, for explaining why a result is stale.
    def changed(old, new, prefix = nil)
      (old.to_h.keys | new.to_h.keys).sort.flat_map do |key|
        name = [ prefix, key ].compact.join(".")
        a = old.to_h[key]
        b = new.to_h[key]
        if a.is_a?(Hash) && b.is_a?(Hash) then changed(a, b, name)
        elsif a != b then [ name ]
        else []
        end
      end
    end

    # Digests of the run-owned trees under work/ (pristine and host): commit,
    # uncommitted changes and lockfiles. A missing tree is nil.
    def work_trees(work)
      %w[pristine host].to_h do |name|
        dir = File.join(work, name)
        [ name, File.exist?(File.join(dir, ".git")) ? tree(dir, lockfiles: %w[Gemfile.lock yarn.lock]) : nil ]
      end
    rescue Error
      %w[pristine host].to_h { |name| [ name, "unreadable" ] }
    end

    def tree(root, lockfiles:)
      commit, = git(root, "rev-parse", "HEAD")
      status, = git(root, "status", "--porcelain=v1", "-z", "--untracked-files=all")
      diff, = git(root, "diff", "HEAD", "--binary", "--no-ext-diff")
      untracked = status.split("\0").select { |line| line.start_with?("?? ") }.map { |line| line[3..] }.sort
      untracked_digest = untracked.map { |path| "#{path}\0#{file_digest(File.join(root, path))}" }.join("\n")
      {
        "commit" => commit.strip,
        "dirty" => !status.empty?,
        "tree_sha256" => Digest::SHA256.hexdigest([ diff, untracked_digest ].join("\0")),
        "lockfiles_sha256" => lockfiles.to_h { |name| [ name, file_digest(File.join(root, name)) ] }
      }
    end

    # Versions of the tools on PATH; they don't change within one command.
    def runtimes
      @runtimes ||= {
        "ruby" => RUBY_VERSION,
        "bundler" => command_version("bundle", "--version"),
        "node" => command_version("node", "--version")
      }
    end

    # host:port of the services a run would use, without user or password.
    def services(env)
      {
        "postgres" => env["DB_HOST"] ? [ env["DB_HOST"], env.fetch("DB_PORT", "5432") ].join(":") : nil,
        "redis" => redis_endpoint(env["REDIS_URL"])
      }.compact
    end

    def redis_endpoint(url)
      return nil if url.to_s.empty?

      uri = URI.parse(url)
      uri.host ? "#{uri.host}:#{uri.port}" : uri.path
    rescue URI::InvalidURIError
      "(unparseable REDIS_URL)"
    end

    def digest_files(root, paths)
      paths.to_h { |path| [ path, file_digest(File.join(root, path)) ] }
    end

    def file_digest(path)
      File.file?(path) ? Digest::SHA256.file(path).hexdigest : nil
    end

    def command_version(*command)
      out, status = Open3.capture2e(*command)
      status.success? ? out.strip.lines.first.to_s.strip : nil
    rescue SystemCallError
      nil
    end

    def git(root, *args)
      out, err, status = Open3.capture3({ "GIT_OPTIONAL_LOCKS" => "0" }, "git", "-C", root, *args, binmode: true)
      raise Error, "git #{args.first} failed in #{root}: #{err.strip}" unless status.success?

      [ out ]
    end

    def canonical(value)
      case value
      when Hash then value.keys.sort.to_h { |k| [ k, canonical(value[k]) ] }
      when Array then value.map { |v| canonical(v) }
      else value
      end
    end
  end
end
