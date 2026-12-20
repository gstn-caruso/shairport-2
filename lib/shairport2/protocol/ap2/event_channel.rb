require "socket"
require_relative "property_list"
require_relative "event_command_exchange"
require_relative "../../pairing/encrypted_stream"

module Shairport2
  module Protocol
    module AP2
      class EventChannel
        PERIOD = 0.2
        LISTEN_BACKLOG = 128
        attr_reader :port

        def initialize(local_address:, cipher:, information:, periodic: nil, diagnostic: ->(_kind, _detail) {})
          @cipher = cipher
          @information = information
          @periodic = periodic
          @diagnostic = diagnostic
          @exchange = EventCommandExchange.new(diagnostic: diagnostic)
          @mutex = Mutex.new
          @stopping = false
          @accepted = nil
          begin
            @listener = TCPServer.new(local_address, 0)
            @listener.listen(LISTEN_BACKLOG)
            @port = @listener.local_address.ip_port
            @wake_reader, @wake_writer = IO.pipe
            @worker = Thread.new { run }
            @worker.report_on_exception = false
          rescue Exception
            release_descriptors
            raise
          end
        end

        def post(command)
          result = @exchange.post_binary_command(PropertyList.dump(command))
          result.count.positive?
        rescue PropertyList::SerializationError => error
          @diagnostic.call(:event_error, error.message)
          false
        end

        def notify_volume(level)
          return false unless level >= 0.0 && level <= 1.0

          post("value" => "dvlc", "volume" => level.to_f, "type" => "sendMediaRemoteCommand",
               "params" => { "volume" => level.to_f })
        end

        def close
          accepted = @mutex.synchronize do
            @stopping = true
            signal_stop
            @accepted
          end
          begin
            accepted&.shutdown(Socket::SHUT_RDWR)
          rescue IOError, SystemCallError
            nil
          end
          @worker&.join unless Thread.current == @worker
          nil
        end

        private

        def run
          accepted = accept_client
          return unless accepted

          selected_cipher = @cipher.call
          return if stopping?

          stream = selected_cipher ? Pairing::EncryptedStream.new(accepted, cipher: selected_cipher) : accepted
          return unless @exchange.attach(stream)

          info = @information.call
          post("type" => "updateInfo", "value" => info) if info
          until stopping?
            return if IO.select([@wake_reader], nil, nil, @periodic ? PERIOD : nil)

            @periodic.call(method(:notify_volume)) unless stopping?
          end
        rescue IOError, SystemCallError => error
          @diagnostic.call(:event_error, error.message) unless stopping?
        rescue StandardError => error
          @diagnostic.call(:event_error, error.message)
        ensure
          begin
            @exchange.close
          ensure
            release_descriptors
          end
        end

        def accept_client
          loop do
            readable, = IO.select([@listener, @wake_reader])
            return if readable.include?(@wake_reader)

            socket = @listener.accept_nonblock(exception: false)
            next if socket == :wait_readable

            return @mutex.synchronize do
              if @stopping
                socket.close
                nil
              else
                @accepted = socket
              end
            end
          end
        end

        def stopping?
          @mutex.synchronize { @stopping }
        end

        def signal_stop
          @wake_writer&.write_nonblock("x", exception: false) unless @wake_writer&.closed?
        rescue IOError, SystemCallError
          nil
        end

        def release_descriptors
          @mutex.synchronize do
            [@accepted, @listener, @wake_reader, @wake_writer].each do |descriptor|
              descriptor.close if descriptor && !descriptor.closed?
            rescue IOError, SystemCallError
              nil
            end
            @accepted = @listener = @wake_reader = @wake_writer = nil
            @stopping = true
          end
        end
      end
    end
  end
end
