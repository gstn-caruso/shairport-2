require "socket"
require_relative "../configuration/configuration_environment"

module Shairport2
  class SystemEnvironment
    def initialize(version:, stderr: $stderr, hostname: Socket.method(:gethostname),
                   interfaces: Socket.method(:getifaddrs), clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
                   wait: Kernel.method(:sleep))
      @version = version
      @stderr = stderr
      @hostname = hostname
      @interfaces = interfaces
      @clock = clock
      @wait = wait
    end

    def call(options)
      address = options.operation == :receive ? hardware_address : Array.new(6, 0)
      ConfigurationEnvironment.new(hostname: hostname, package_version: @version.package_version,
                                   detailed_version: @version.detailed_version, firmware_version: @version.firmware_version,
                                   hardware_address: address, endianness: endianness, interface_index: method(:interface_index))
    end

    private

    def hostname
      @hostname.call
    rescue SystemCallError
      ""
    end

    def endianness
      case [0x01020304].pack("I").bytes
      when [4, 3, 2, 1] then :little
      when [1, 2, 3, 4] then :big
      else :pdp
      end
    end

    def hardware_address
      deadline = @clock.call + 10.0
      loop do
        candidate = available_interfaces.find do |interface|
          interface.addr&.afamily == Socket::AF_PACKET &&
            (interface.flags & Socket::IFF_UP) != 0 && (interface.flags & Socket::IFF_RUNNING) != 0 &&
            (interface.flags & Socket::IFF_LOOPBACK).zero?
        end
        if candidate
          # Linux sockaddr_ll stores sll_halen at byte 11 and sll_addr at byte 12.
          sockaddr = candidate.addr.to_sockaddr
          length = [sockaddr.getbyte(11), 6].min
          address = sockaddr.byteslice(12, length).bytes
          return address + Array.new(6 - address.size, 0)
        end
        @wait.call(0.1)
        break if @clock.call >= deadline
      end
      @stderr.puts("Can't create a device ID -- no valid MAC address can be found.")
      Array.new(6, 0)
    end

    def interface_index(name)
      available_interfaces.find { |interface| interface.name == name }&.ifindex || 0
    end

    def available_interfaces
      @interfaces.call
    rescue SystemCallError
      []
    end
  end
end
