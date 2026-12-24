# frozen_string_literal: true

require "socket"

# Prints a loopback address on which nothing uses the port, for `servers.sh
# start --address free`:
#
#   ruby script/federation/free_address.rb [PORT]
#
# GitHub's runners sometimes have a program, outbound-proxy, on 127.0.0.2:443.
# No fixed address is safe from that, so this tries several. Only Linux answers
# on all of them.
module FreeAddress
  class None < StandardError; end

  CANDIDATES = (1..20).map { |number| "127.93.4.#{number}" }.freeze
  LISTEN = ->(address, port) { TCPServer.new(address, port).close }

  def self.find(port, candidates = CANDIDATES, listen: LISTEN)
    problems = candidates.map do |address|
      listen.call(address, port)
      return address
    rescue SystemCallError => e
      e.message
    end
    raise None, "no address of this machine has port #{port} free: #{problems.uniq.join('; ')}"
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    puts FreeAddress.find(Integer(ARGV.fetch(0, "443")))
  rescue FreeAddress::None => e
    abort "error: #{e.message}"
  end
end
