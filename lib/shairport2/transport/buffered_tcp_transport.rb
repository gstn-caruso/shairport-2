require "socket"
require_relative "bounded_byte_queue"
require_relative "transport_error"

module Shairport2
  module Transport
    class BufferedTcpTransport
      def initialize(listener, capacity:, name: "buffered-audio")
        @listener = listener
        @queue = BoundedByteQueue.new(capacity)
        @name = name
        @mutex = Mutex.new
        @joining = Mutex.new
        @attempted = @stopping = false
      end

      def start
        @mutex.synchronize do
          raise TransportError.new(:already_started, Errno::EALREADY::Errno) if @attempted

          @attempted = true
          raise TransportError.new(:stopped, Errno::ECANCELED::Errno) if @stopping

          unless @listener.getsockopt(Socket::SOL_SOCKET, Socket::SO_ACCEPTCONN).int == 1
            @queue.fail(Errno::EINVAL::Errno)
            raise TransportError.new(:invalid_listener, Errno::EINVAL::Errno)
          end
          @wake_read, @wake_write = IO.pipe
          @worker = Thread.new { run }
        rescue SystemCallError => error
          @queue.fail(error.errno)
          close_wake_pipe
          raise TransportError.new(:start_failed, error.errno)
        rescue ThreadError
          @queue.fail(Errno::EAGAIN::Errno)
          close_wake_pipe
          raise TransportError.new(:start_failed, Errno::EAGAIN::Errno)
        end
        self
      end

      def read_exact(length)
        @queue.read_exact(length)
      end

      def request_stop
        @mutex.synchronize do
          @stopping = true
          @queue.stop
          @wake_write&.write_nonblock(".", exception: false)
        end
      end

      def join
        @joining.synchronize do
          worker = @mutex.synchronize { @worker }
          begin
            worker&.value
          ensure
            @mutex.synchronize { close_wake_pipe }
          end
        end
      end

      def stop
        request_stop
        join
      end

      private

      def close_wake_pipe
        @wake_read&.close
        @wake_write&.close
        @wake_read = @wake_write = nil
      end

      def run
        Thread.current.name = @name
        socket = nil
        begin
          while !socket
            return unless readable?(@listener)

            accepted = @listener.accept_nonblock(exception: false)
            socket = accepted.is_a?(Array) ? accepted.first : accepted unless accepted == :wait_readable
          end
          while readable?(socket)
            bytes = socket.recv_nonblock(4096, exception: false)
            next if bytes == :wait_readable
            if bytes.nil? || bytes.empty?
              @queue.finish
              return
            end
            appended = @queue.append(bytes)
            return unless appended.status == :complete
            if appended.remaining > 16_384
              return if IO.select([@wake_read], nil, nil, 0.01)
            end
          end
        rescue SystemCallError => error
          @queue.fail(error.errno)
        rescue IOError
          @queue.fail(Errno::EBADF::Errno)
        rescue StandardError
          @queue.fail(Errno::EIO::Errno)
          raise
        ensure
          socket&.close
        end
      end

      def readable?(socket)
        ready = IO.select([@wake_read, socket])
        !ready.first.include?(@wake_read) && !@mutex.synchronize { @stopping }
      end
    end
  end
end
