require "socket"
require_relative "shared_clock_memory"

module Shairport2
  module Timing
    class ControlClient
      DEFAULT_PORT = 9000

      def initialize(name: SharedClockMemory::DEFAULT_NAME, host: "localhost", port: DEFAULT_PORT)
        @name = name
        @host = host
        @port = port
      end

      def send_message(command)
        address = Addrinfo.getaddrinfo(@host, @port, Socket::AF_UNSPEC, Socket::SOCK_DGRAM).first
        Socket.open(address.afamily, Socket::SOCK_DGRAM) do |socket|
          socket.send("#{@name} #{command}\0", 0, address)
        end
      end
    end
  end
end
