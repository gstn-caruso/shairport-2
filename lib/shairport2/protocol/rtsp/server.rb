require "socket"

module Shairport2
  module Protocol
    module RTSP
      class Server
        attr_reader :port

        def initialize(port:, conversation_factory:, host: nil, timeout_seconds: 60, diagnostic: ->(_kind, _detail) {})
          @conversation_factory = conversation_factory
          @timeout_seconds = timeout_seconds
          @diagnostic = diagnostic
          @connections = {}
          @stopping = false
          @connection_id = 0
          @reader, @writer = IO.pipe
          @listeners = Socket.tcp_server_sockets(host, port)
          @port = @listeners.first.local_address.ip_port
          @listeners.each { |listener| listener.listen(255) }
        rescue Exception
          close
          raise
        end

        def run
          loop do
            readable = IO.select([@reader, *@listeners]).first
            break if readable.include?(@reader)

            reap_finished
            readable.each { |listener| accept(listener) }
          end
        ensure
          close
        end

        # A pipe allows a signal trap to wake the listening loop without taking
        # any locks or interrupting resource cleanup in session threads.
        def stop
          @stopping = true
          @writer.write_nonblock("x", exception: false) unless @writer.closed?
        rescue IOError, SystemCallError
          nil
        end

        def close
          @stopping = true
          @listeners&.each { |listener| close_socket(listener) }
          @connections.each_key { |socket| close_socket(socket) }
          @connections.each_value(&:join)
          @connections.clear
          @reader&.close unless @reader&.closed?
          @writer&.close unless @writer&.closed?
        end

        def stopping? = @stopping

        private

        def accept(listener)
          accepted = listener.accept_nonblock(exception: false)
          return if accepted == :wait_readable

          socket, = accepted
          configure_keepalive(socket) if @timeout_seconds
          @connection_id += 1
          connection_id = @connection_id
          @connections[socket] = Thread.new do
            begin
              @conversation_factory.call(socket, connection_id).run
            rescue StandardError, LoadError => error
              @diagnostic.call(:session_error, error)
            ensure
              close_socket(socket)
            end
          end
        rescue Exception
          close_socket(socket)
          raise
        end

        def close_socket(socket)
          socket&.close unless socket&.closed?
        rescue IOError, SystemCallError
          nil
        end

        def reap_finished
          @connections.delete_if do |_socket, worker|
            next false if worker.alive?

            worker.join
            true
          end
        end

        def configure_keepalive(socket)
          socket.setsockopt(Socket::SOL_SOCKET, Socket::SO_KEEPALIVE, 1)
          socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_KEEPIDLE, @timeout_seconds - 25)
          socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_KEEPCNT, 5)
          socket.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_KEEPINTVL, 5)
        rescue SystemCallError => error
          @diagnostic.call(:keepalive, error)
        end
      end
    end
  end
end
