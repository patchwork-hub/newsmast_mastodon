# frozen_string_literal: true

# Runs one verification command, prints its output and records the outcome:
#
#   ruby script/ci/record_step.rb --dir DIR --name build -- yarn build:production
#
# Writes DIR/<name>.log and DIR/<name>.step.json, then exits with the command's
# status. script/ci/check_verification.rb reads both, so a step that never ran
# is told apart from one that passed. Standard library only.

require "fileutils"
require "json"
require "open3"
require "optparse"

module RecordStep
  module_function

  def run(argv, out: $stdout)
    options = {}
    parser = OptionParser.new do |o|
      o.on("--dir DIR") { |value| options[:dir] = value }
      o.on("--name NAME") { |value| options[:name] = value }
    end
    command = parser.order(argv)
    unless options[:dir] && options[:name]&.match?(/\A[a-z][a-z0-9-]*\z/) && command.any?
      out.puts "Usage: record_step.rb --dir DIR --name NAME -- COMMAND [ARG...]"
      return 2
    end

    FileUtils.mkdir_p(options[:dir])
    base = File.join(options[:dir], options[:name])
    FileUtils.rm_f("#{base}.step.json")
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    code = execute(command, "#{base}.log", out)
    record = { "command" => command, "exit_code" => code,
               "seconds" => (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round }
    File.write("#{base}.step.json", "#{JSON.pretty_generate(record)}\n")
    code
  end

  def execute(command, log_path, out)
    File.open(log_path, "w") do |log|
      Open3.popen2e(*command) do |stdin, output, thread|
        stdin.close
        output.each_line do |line|
          log.write(line)
          out.write(line)
        end
        status = thread.value
        # Like a shell: a command killed by a signal has no exit status.
        status.exitstatus || (128 + status.termsig.to_i)
      end
    rescue Errno::ENOENT, Errno::EACCES => e
      log.puts(e.message)
      out.puts(e.message)
      127
    end
  end
end

exit RecordStep.run(ARGV.dup) if $PROGRAM_NAME == __FILE__
