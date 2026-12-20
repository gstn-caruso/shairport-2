# SPDX-License-Identifier: GPL-2.0-only
# Socket lifecycle and awakening sequence adapted from NQPTP.
# Copyright (c) 2021-2022 Mike Brady.

require "socket"
require_relative "clock_identity"
require_relative "companion_clock"
require_relative "control_client"

module Shairport2
  module Timing
    class CompanionRuntime
      MAX_DATAGRAM = 4096
      attr_reader :event_port, :general_port, :control_port

      def initialize(name: SharedClockMemory::DEFAULT_NAME, ptp_address: nil, control_address: "localhost",
                     event_port: 319, general_port: 320, control_port: ControlClient::DEFAULT_PORT,
                     clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond) },
                     clock_id: ClockIdentity.local, sleep_for: ->(seconds) { sleep(seconds) },
                     logger: ->(_level, _message) {})
        @clock = clock
        @clock_id = clock_id
        @sleep_for = sleep_for
        @logger = logger
        @sockets = []
        @bound_endpoints = {}
        begin
          @event_port = bind_endpoints(ptp_address, event_port)
          @general_port = bind_endpoints(ptp_address, general_port)
          @control_port = bind_endpoints(control_address, control_port)
          @memory = SharedClockMemory.create(name: name)
          @state = CompanionClock.new(name: name, publish: @memory.method(:publish), awaken: method(:awaken))
          @next_broadcast = @clock.call + 100_000_000
        rescue Exception
          close
          raise
        end
      end

      def poll_once(timeout_ms = 10)
        raise IOError, "companion runtime is closed" if @sockets.empty?

        readable, = IO.select(@sockets, nil, nil, timeout_ms / 1000.0)
        readable&.each do |socket|
          datagram = socket.recvmsg_nonblock(MAX_DATAGRAM, 0, 0, exception: false)
          time = @clock.call
          next if datagram == :wait_readable

          bytes, sender, flags = datagram
          next unless (flags & (Socket::MSG_TRUNC | Socket::MSG_CTRUNC)).zero?

          port, = @bound_endpoints.fetch(socket)
          if port == @control_port
            @logger.call(2, "Control message: #{bytes.inspect}")
            @state.control(bytes, time)
          elsif sender.ip? && sender.ip_port == port
            # inet_ntop in the reference supplies an address without a scope ID.
            address = sender.ip_address
            scope = address.index("%".freeze)
            address = address.byteslice(0, scope) if scope
            @state.receive(bytes, address, time)
          end
        end
        now = @clock.call
        @next_broadcast = @state.broadcast(now) if now >= @next_broadcast
        true
      rescue Errno::EINTR
        true
      end

      def run(stop: -> { false })
        poll_once until stop.call
      end

      def close
        begin
          @memory&.close
          @memory = nil
        ensure
          @sockets.each(&:close)
          @sockets.clear
          @bound_endpoints.clear
        end
      end

      private

      def bind_endpoints(host, port)
        hosts = host == "localhost" ? ["127.0.0.1", "::1"] : [host]
        initial_count = @sockets.size
        hosts.each do |address|
          candidates = Addrinfo.getaddrinfo(address, port, Socket::AF_UNSPEC, Socket::SOCK_DGRAM,
                                             0, Socket::AI_PASSIVE | Socket::AI_NUMERICSERV)
          candidates.select(&:ip?).each do |candidate|
            begin
              socket = Socket.new(candidate.afamily, Socket::SOCK_DGRAM)
            rescue Errno::EAFNOSUPPORT, Errno::EPROTONOSUPPORT
              next
            end
            @sockets << socket
            socket.setsockopt(Socket::IPPROTO_IPV6, Socket::IPV6_V6ONLY, 1) if candidate.ipv6?
            # With port zero, all addresses share the first allocated port.
            begin
              socket.bind(Socket.sockaddr_in(port, candidate.ip_address))
            rescue SystemCallError => error
              raise SystemCallError.new("bind required UDP port #{port}; stop any conflicting NQPTP or PTP service before activation", error.errno)
            end
            port = socket.local_address.ip_port
            @bound_endpoints[socket] = [port, candidate.afamily]
          end
        end
        raise Errno::EAFNOSUPPORT, "no supported UDP endpoint" if @sockets.size == initial_count

        port
      end

      def awaken(peer, family, priority1, priority2)
        socket = @sockets.find do |candidate|
          @bound_endpoints.fetch(candidate) == [@general_port, family]
        end
        return unless socket

        address = Addrinfo.getaddrinfo(peer, @general_port, Socket::AF_UNSPEC, Socket::SOCK_DGRAM,
                                      0, Socket::AI_ADDRCONFIG).first
        first_priority1, first_priority2 = priority1 > 2 ? [priority1 - 1, priority2] : [248, 248]
        send_announcement(socket, address, first_priority1, first_priority2)
        @sleep_for.call(0.15)
        second_priority = priority1 < 254 ? priority1 + 1 : 250
        send_announcement(socket, address, second_priority, priority2)
      rescue SocketError, SystemCallError => error
        @logger.call(1, "Wakeup announcement to #{peer}: #{error.message}")
      end

      def send_announcement(socket, address, priority1, priority2)
        socket.send(PtpPacket.awakening_announcement(@clock_id, priority1, priority2), 0, address)
        @logger.call(2, "Sent awakening announcement to #{address.ip_address}")
      rescue SystemCallError => error
        @logger.call(1, "Wakeup announcement to #{address.ip_address}: #{error.message}")
      end
    end
  end
end
