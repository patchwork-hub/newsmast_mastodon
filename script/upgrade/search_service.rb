# frozen_string_literal: true

require "fileutils"
require "json"
require "net/http"
require "open3"
require "socket"

module NewsmastUpgrade
  # A disposable Elasticsearch or OpenSearch node for one run. Its data and
  # logs live in work/services/search, it listens on 127.0.0.1 only, and its
  # cluster name is derived from the run id. That name is the identity
  # checked before any step that writes to it: a node on the recorded port
  # with another cluster name is someone else's, and is never used.
  class SearchService
    BINARIES = %w[opensearch elasticsearch].freeze
    STATE = "search.json"
    # Tells local_host_check.sh which search node to use.
    PORT_VARIABLE = "NEWSMAST_UPGRADE_ES_PORT"

    # Why no search engine can start on this machine, or nil. Asking for the
    # version runs its Java, which is what is usually missing.
    def self.unusable(env: ENV, spawn: nil)
      binary = BINARIES.find { |name| find_executable(name, env) }
      return "Neither opensearch nor elasticsearch is on PATH" unless binary

      spawn ||= ->(*command) { Open3.capture2e(*command).then { |out, st| [ out, st.success? ] } }
      out, ok = spawn.call(find_executable(binary, env), "--version")
      return if ok

      variable = binary == "opensearch" ? "OPENSEARCH_JAVA_HOME" : "ES_JAVA_HOME"
      "#{binary} doesn't run here: #{out.to_s.strip.lines.last.to_s.strip} (to use another Java, set #{variable})"
    end

    def self.find_executable(name, env)
      env.fetch("PATH", "").split(File::PATH_SEPARATOR).map { |dir| File.join(dir, name) }
         .find { |path| File.file?(path) && File.executable?(path) }
    end

    # http: ->(port) { parsed JSON from GET / or nil }
    # spawn: ->(*command) { [output, success] }
    # port: -> { a free TCP port on 127.0.0.1 }
    # process: ->(pid) { the command line of a running process, or "" }
    def initialize(work, run_id, env: ENV, http: nil, spawn: nil, port: nil, process: nil, sleeper: ->(s) { sleep(s) }, timeout: 120)
      @port = port || method(:free_port)
      @process = process || ->(pid) { Open3.capture2e("ps", "-ww", "-p", pid.to_s, "-o", "command=").first }
      @dir = File.join(work, "services", "search")
      @run_id = run_id
      @env = env
      @http = http || method(:get_root)
      @spawn = spawn || method(:run_to_file)
      @sleeper = sleeper
      @timeout = timeout
    end

    def cluster_name = "nmup-#{@run_id.downcase.gsub(/[^a-z0-9-]/, '-')}"

    def state
      JSON.parse(File.read(File.join(@dir, STATE)))
    rescue Errno::ENOENT, JSON::ParserError
      nil
    end

    # The variables a host step needs to use this node, or {} when the run
    # has none.
    def host_env
      current = state
      current ? { PORT_VARIABLE => current["port"].to_s } : {}
    end

    def start
      return { "status" => "passed", "detail" => "#{cluster_name} already running on port #{state['port']}" } if state && !problem

      binary = BINARIES.find { |name| executable(name) }
      unless binary
        return { "status" => "blocked",
                 "detail" => "no opensearch or elasticsearch on PATH; install one, or mark search not applicable in " \
                             "config/upgrade_policy.yml with a reason" }
      end

      FileUtils.mkdir_p([ File.join(@dir, "data"), File.join(@dir, "logs") ])
      http_port = @port.call
      transport_port = @port.call
      settings = {
        "cluster.name" => cluster_name, "node.name" => cluster_name, "discovery.type" => "single-node",
        "network.host" => "127.0.0.1", "http.port" => http_port, "transport.port" => transport_port,
        "path.data" => File.join(@dir, "data"), "path.logs" => File.join(@dir, "logs")
      }
      settings[binary == "opensearch" ? "plugins.security.disabled" : "xpack.security.enabled"] = binary == "opensearch"
      command = [ executable(binary), "-d", "-p", File.join(@dir, "pid") ] + settings.flat_map { |k, v| [ "-E", "#{k}=#{v}" ] }
      out, ok = @spawn.call(*command)
      return { "status" => "failed", "detail" => "#{binary} did not start: #{out.to_s.strip.lines.last}" } unless ok

      File.write(File.join(@dir, STATE), "#{JSON.generate('port' => http_port, 'cluster_name' => cluster_name, 'binary' => binary)}\n")
      waited = 0
      until (identity = @http.call(http_port))
        return { "status" => "failed", "detail" => "#{binary} did not answer on port #{http_port} within #{@timeout}s" } if waited >= @timeout

        @sleeper.call(2)
        waited += 2
      end
      return { "status" => "failed", "detail" => mismatch(identity) } if identity["cluster_name"] != cluster_name

      { "status" => "passed", "detail" => "#{binary} #{identity.dig('version', 'number')} as #{cluster_name} on 127.0.0.1:#{http_port}" }
    end

    # Why the recorded node can't be used, or nil when it is this run's.
    def problem
      current = state
      return nil unless current

      identity = @http.call(current["port"])
      return "the run's search node on port #{current['port']} is not answering" unless identity

      identity["cluster_name"] == cluster_name ? nil : mismatch(identity)
    end

    # Stops the run's node. A crashed node leaves its PID file behind and the
    # system may give that PID to another process, so nothing is signalled
    # unless it is this run's. search.json stays: it makes later steps refuse
    # to run without the node.
    def stop
      path = File.join(@dir, "pid")
      pid = File.read(path).to_i
      return unless pid.positive? && own_process?(pid)

      Process.kill("TERM", pid)
      FileUtils.rm_f(path)
    rescue Errno::ENOENT, Errno::ESRCH, Errno::EPERM
      nil
    end

    private

    # The node answers under the run's name, or (while it can't answer) the
    # process was started with that name or with the run's directory.
    def own_process?(pid)
      return true if state && problem.nil?

      command = @process.call(pid).to_s
      command.include?("cluster.name=#{cluster_name}") || command.include?("#{@dir}/")
    end

    def mismatch(identity)
      "the search node answering is cluster #{identity['cluster_name'].inspect}, not this run's #{cluster_name}"
    end

    # The node goes on in the background with its starter's output. Reading that
    # through a pipe would wait until the node stops, so it goes to a file.
    def run_to_file(*command)
      path = File.join(@dir, "logs", "start.log")
      success = system(*command, in: File::NULL, out: path, err: %i[child out])
      [ File.read(path), success == true ]
    end

    def executable(name) = self.class.find_executable(name, @env)

    def free_port
      server = TCPServer.new("127.0.0.1", 0)
      server.addr[1]
    ensure
      server&.close
    end

    def get_root(port)
      response = Net::HTTP.start("127.0.0.1", port, open_timeout: 2, read_timeout: 5) { |http| http.get("/") }
      response.is_a?(Net::HTTPSuccess) ? JSON.parse(response.body) : nil
    rescue SystemCallError, Net::OpenTimeout, Net::ReadTimeout, JSON::ParserError, IOError
      nil
    end
  end
end
