require "socket"
require_relative "transport_error"

module Shairport2
  module Transport
    DatagramReceive = Data.define(:status, :bytes, :peer, :error_code)
    DatagramSend = Data.define(:count, :error_code, :stopped)

    class RemoteControlPeer
      def initialize
        @mutex = Mutex.new
      end

      def capture_if_absent(address)
        return false unless address.is_a?(Addrinfo) && address.ip?

        @mutex.synchronize do
          return false if @peer

          @peer = Addrinfo.new(address.to_sockaddr, address.afamily, Socket::SOCK_DGRAM)
          true
        end
      end

      def snapshot
        @mutex.synchronize { @peer }
      end

      def clear
        @mutex.synchronize { @peer = nil }
      end
    end

    # Close waits for active IO leases, so a stopped receiver cannot accidentally
    # use a closed descriptor that the OS reassigned to another session.
    class DatagramChannel
      def initialize(socket)
        unless socket.getsockopt(Socket::SOL_SOCKET, Socket::SO_TYPE).int == Socket::SOCK_DGRAM
          raise TransportError.new(:invalid_datagram_socket, Errno::EINVAL::Errno)
        end

        @socket = socket
        @wake_read, @wake_write = IO.pipe
        @mutex = Mutex.new
        @released = ConditionVariable.new
        @operations = 0
        @active = @stopping = @closed = false
      end

      def activate
        @mutex.synchronize { @active = true unless @stopping || @closed }
      end

      def deactivate
        @mutex.synchronize { @active = false }
      end

      def active?
        @mutex.synchronize { @active && !@stopping }
      end

      def receive(timeout: nil, maximum: 4096)
        return DatagramReceive.new(:stopped, "".b, nil, 0) unless acquire(false)

        begin
          loop do
            ready = IO.select([@wake_read, @socket], nil, nil, timeout)
            return DatagramReceive.new(:error, "".b, nil, Errno::EAGAIN::Errno) unless ready
            return DatagramReceive.new(:stopped, "".b, nil, 0) if ready.first.include?(@wake_read)

            packet = @socket.recvfrom_nonblock(maximum, 0, exception: false)
            next if packet == :wait_readable

            bytes, peer = packet
            return DatagramReceive.new(:complete, bytes.freeze, peer, 0)
          end
        rescue SystemCallError => error
          DatagramReceive.new(:error, "".b, nil, error.errno)
        ensure
          release
        end
      end

      def send_to(bytes, peer)
        return DatagramSend.new(-1, Errno::ECANCELED::Errno, true) unless acquire(true)

        begin
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 0.1
          loop do
            return DatagramSend.new(-1, Errno::ECANCELED::Errno, true) if stopping?

            count = @socket.sendmsg_nonblock(bytes, 0, peer, exception: false)
            return DatagramSend.new(count, 0, false) unless count == :wait_writable

            remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            return DatagramSend.new(-1, Errno::EAGAIN::Errno, false) unless remaining.positive?

            ready = IO.select([@wake_read], [@socket], nil, remaining)
            return DatagramSend.new(-1, Errno::EAGAIN::Errno, false) unless ready
            return DatagramSend.new(-1, Errno::ECANCELED::Errno, true) if ready.first.include?(@wake_read)
          end
        rescue SystemCallError => error
          DatagramSend.new(-1, error.errno, false)
        ensure
          release
        end
      end

      def request_stop
        @mutex.synchronize do
          stop_under_lock
        end
      end

      def close
        @mutex.synchronize do
          return if @closed

          stop_under_lock
          @released.wait(@mutex) until @operations.zero?
          return if @closed

          @socket.close
          @wake_read.close
          @wake_write.close
          @closed = true
        end
      end

      private

      def acquire(require_active)
        @mutex.synchronize do
          return false if @stopping || @closed || (require_active && !@active)

          @operations += 1
          true
        end
      end

      def release
        @mutex.synchronize do
          @operations -= 1
          @released.broadcast
        end
      end

      def stopping?
        @mutex.synchronize { @stopping }
      end

      def stop_under_lock
        return if @stopping

        @active = false
        @stopping = true
        @wake_write.write_nonblock(".", exception: false)
      end
    end
  end
end
