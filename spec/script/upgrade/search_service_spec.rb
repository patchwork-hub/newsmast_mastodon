# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require_relative "../../../script/upgrade/cli"

RSpec.describe NewsmastUpgrade::SearchService do
  let(:run_id) { "20261214T120000Z-abc123" }
  let(:name) { "nmup-20261214t120000z-abc123" }
  let(:spawned) { [] }

  around do |example|
    Dir.mktmpdir do |root|
      @work = File.join(root, "work")
      @bin = File.join(root, "bin")
      FileUtils.mkdir_p([ @work, @bin ])
      example.run
    end
  end

  def install(binary)
    File.write(File.join(@bin, binary), "#!/bin/sh\n")
    File.chmod(0o755, File.join(@bin, binary))
  end

  def service(answers: ->(_port) { { "cluster_name" => name, "version" => { "number" => "7.17.4" } } }, spawn_ok: true)
    described_class.new(@work, run_id, env: { "PATH" => @bin }, http: answers, sleeper: ->(_) { },
                                       spawn: ->(*command) { spawned << command && [ "started", spawn_ok ] },
                                       port: -> { @next_port = (@next_port || 19_200) + 1 }, timeout: 4)
  end

  it "blocks with a way forward when no search engine is installed" do
    result = service.start
    expect(result["status"]).to eq("blocked")
    expect(result["detail"]).to include("no opensearch or elasticsearch on PATH", "not applicable in config/upgrade_policy.yml")
  end

  it "starts a node on loopback with the run's own name, data and logs, and checks who answers" do
    install("elasticsearch")
    result = service.start
    expect(result).to include("status" => "passed")
    expect(result["detail"]).to eq("elasticsearch 7.17.4 as #{name} on 127.0.0.1:19201")
    command = spawned.first
    expect(command.first).to eq(File.join(@bin, "elasticsearch"))
    expect(command).to include("http.port=19201", "transport.port=19202", "cluster.name=#{name}", "network.host=127.0.0.1", "discovery.type=single-node",
                               "path.data=#{@work}/services/search/data", "xpack.security.enabled=false")
    port = JSON.parse(File.read(File.join(@work, "services/search/search.json")))["port"]
    expect(service.host_env).to eq("NEWSMAST_UPGRADE_ES_PORT" => port.to_s)
  end

  it "fails when another cluster answers, or nothing does" do
    install("opensearch")
    expect(service(answers: ->(_) { { "cluster_name" => "production" } }).start["detail"])
      .to eq("the search node answering is cluster \"production\", not this run's #{name}")
    expect(spawned.first).to include("plugins.security.disabled=true")
    expect(service(answers: ->(_) { }).start["detail"]).to match(/did not answer on port \d+ within 4s/)
    FileUtils.rm_rf(File.join(@work, "services/search"))
    expect(service(spawn_ok: false).start).to include("status" => "failed", "detail" => "opensearch did not start: started")
  end

  it "reuses the run's running node, and reports a recorded node that is gone or replaced" do
    install("elasticsearch")
    service.start
    spawned.clear
    expect(service.start["detail"]).to start_with("#{name} already running")
    expect(spawned).to be_empty
    expect(service.problem).to be_nil
    expect(service(answers: ->(_) { }).problem).to match(/not answering/)
    expect(service(answers: ->(_) { { "cluster_name" => "other" } }).problem).to include("cluster \"other\"")
  end

  it "has no host settings, and nothing to check, before it starts" do
    expect(service.host_env).to eq({})
    expect(service.problem).to be_nil
  end
end
