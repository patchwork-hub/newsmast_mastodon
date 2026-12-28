# frozen_string_literal: true

require "open3"
require "yaml"
require_relative "../../../script/federation/free_address"

RSpec.describe FreeAddress do
  let(:root) { File.expand_path("../../..", __dir__) }

  # A stand-in for the network: what each address does when something wants its port.
  def listen(answers)
    lambda do |address, _port|
      error = answers.fetch(address)
      raise error if error
    end
  end

  it "takes the first address whose port nothing uses" do
    answers = { "127.0.0.3" => Errno::EADDRINUSE, "127.0.0.4" => Errno::EADDRNOTAVAIL, "127.0.0.5" => nil }
    expect(described_class.find(443, answers.keys, listen: listen(answers))).to eq("127.0.0.5")
  end

  it "says why there is none" do
    answers = { "127.0.0.3" => Errno::EADDRINUSE, "127.0.0.4" => Errno::EACCES }
    expect { described_class.find(443, answers.keys, listen: listen(answers)) }
      .to raise_error(described_class::None, /no address.*port 443.*Address already in use.*Permission denied/m)
  end

  it "notices a real server, and leaves a free port free" do
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    expect { described_class.find(port, [ "127.0.0.1" ]) }.to raise_error(described_class::None, /Address already in use/)
    server.close
    2.times { expect(described_class.find(port, [ "127.0.0.1" ])).to eq("127.0.0.1") }
  end

  it "only offers addresses of this machine, and not the one that GitHub's runners sometimes use" do
    expect(described_class::CANDIDATES.size).to be > 5
    expect(described_class::CANDIDATES).to all(start_with("127."))
    expect(described_class::CANDIDATES).not_to include("127.0.0.1", "127.0.0.2")
  end

  it "stops servers.sh when there is none, before it creates anything" do
    Dir.mktmpdir do |dir|
      FileUtils.cp(File.join(root, "script/federation/servers.sh"), dir)
      File.write(File.join(dir, "free_address.rb"), 'abort "error: none"')
      FileUtils.mkdir_p(File.join(dir, "host/config"))
      FileUtils.touch(File.join(dir, "host/config/puma.rb"))
      env = { "RAILS_ENV" => "test", "DB_HOST" => "x", "HOME_REDIS_URL" => "redis://x/1", "AWAY_REDIS_URL" => "redis://x/2" }
      output, status = Open3.capture2e(env, "bash", File.join(dir, "servers.sh"), "start", "--host", "#{dir}/host", "--dir", "#{dir}/work", "--address", "free")
      expect(output).to eq("error: none\n")
      expect(status).not_to be_success
      expect(File).not_to exist(File.join(dir, "work"))
    end
  end

  it "is what CI uses, instead of a fixed address" do
    run = YAML.safe_load_file(File.join(root, ".github/workflows/staging-smoke.yml"), aliases: true).dig("jobs", "rehearse", "steps").filter_map { |step| step["run"] }.find { |text| text.include?("rehearse.sh") }
    expect(run).to include("--address free", "ss -Hltnp")
  end
end
