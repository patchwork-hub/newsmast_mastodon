# frozen_string_literal: true

require "fileutils"
require "json"
require "securerandom"
require "time"

module NewsmastUpgrade
  class Error < StandardError
    # 2: invalid invocation, 3: blocked (a prerequisite or a busy run).
    def exit_code = 2
  end

  class Blocked < Error
    def exit_code = 3
  end

  # Local upgrade runs under <gem>/tmp/upgrade/<target>/<run-id>/ (ignored by
  # Git). Each run has a state.json written atomically and a lock file that
  # one command at a time may hold.
  class RunStore
    SCHEMA_VERSION = 1
    RUN_ID = /\A\d{8}T\d{6}Z-\h{6}\z/

    attr_reader :base

    def initialize(gem_root, target)
      @base = File.join(gem_root, "tmp", "upgrade", target)
    end

    def run_ids
      return [] unless Dir.exist?(base)

      Dir.children(base).select { |id| id.match?(RUN_ID) && File.file?(File.join(base, id, "state.json")) }.sort
    end

    def create(now: Time.now.utc)
      id = "#{now.strftime('%Y%m%dT%H%M%SZ')}-#{SecureRandom.hex(3)}"
      FileUtils.mkdir_p(File.join(base, id))
      Run.new(File.join(base, id), id)
    end

    # The run to resume: the one asked for, or the only one there is.
    def select(run_id)
      if run_id
        raise Error, "run #{run_id} is not a run id" unless run_id.match?(RUN_ID)
        raise Error, "no run #{run_id} under #{base}" unless run_ids.include?(run_id)

        return Run.new(File.join(base, run_id), run_id)
      end

      case run_ids.size
      when 0 then raise Blocked, "no runs under #{base}; start one with `bin/upgrade plan`"
      when 1 then Run.new(File.join(base, run_ids.first), run_ids.first)
      else
        raise Error, "#{run_ids.size} runs exist (#{run_ids.join(', ')}); choose one with --run"
      end
    end
  end

  class Run
    attr_reader :dir, :id

    def initialize(dir, id)
      @dir = dir
      @id = id
    end

    def state_path = File.join(dir, "state.json")

    def state
      return nil unless File.file?(state_path)

      JSON.parse(File.read(state_path))
    rescue JSON::ParserError => e
      raise Error, "#{state_path} is not valid JSON (#{e.message}); the run can't be resumed"
    end

    # Holds the run's lock for the block. Another command on the same run
    # fails at once instead of waiting.
    def locked
      File.open(File.join(dir, "lock"), File::RDWR | File::CREAT, 0o600) do |file|
        raise Blocked, "run #{id} is in use by another bin/upgrade command" unless file.flock(File::LOCK_EX | File::LOCK_NB)

        yield self
      end
    end

    # One line per command that used the run, for the trial's records
    # (script/upgrade/trial_scorecard.rb).
    def log_command(entry)
      File.write(File.join(dir, "commands.jsonl"), "#{JSON.generate(entry)}\n", mode: "a", perm: 0o600)
    end

    # Writes state.json so readers see either the old or the new content,
    # never a partial file.
    def write_state(state)
      write_atomic(state_path, "#{JSON.pretty_generate(sort_keys(state))}\n")
    end

    def write_atomic(path, content)
      tmp = "#{path}.tmp-#{Process.pid}-#{SecureRandom.hex(4)}"
      File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
        file.write(content)
        file.flush
        file.fsync
      end
      File.rename(tmp, path)
    ensure
      FileUtils.rm_f(tmp) if tmp && File.exist?(tmp)
    end

    private

    def sort_keys(value)
      case value
      when Hash then value.keys.sort.to_h { |k| [ k, sort_keys(value[k]) ] }
      when Array then value.map { |v| sort_keys(v) }
      else value
      end
    end
  end
end
