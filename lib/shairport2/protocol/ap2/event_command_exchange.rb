module Shairport2
  module Protocol
    module AP2
      class EventCommandExchange
        REPLY_CAPACITY = 4096
        Result = Data.define(:status, :count, :reply)

        def initialize(diagnostic: ->(_kind, _detail) {})
          @diagnostic = diagnostic
          @mutex = Mutex.new
          @channel = nil
        end

        def attach(channel)
          return false unless channel

          @mutex.synchronize do
            if @channel
              channel.close
              return false
            end
            @channel = channel
            true
          end
        end

        def close
          @mutex.synchronize do
            @channel&.close
            @channel = nil
          end
        end

        def post_binary_command(body)
          @mutex.synchronize do
            unless @channel
              @diagnostic.call(:not_open, nil)
              return Result.new(:not_open, -1, "".b)
            end

            header = "POST /command RTSP/1.0\r\nContent-Length: #{body.bytesize}\r\nContent-Type: application/x-apple-binary-plist\r\n\r\n".b
            packet = header + body
            return Result.new(:write_failed, -1, "".b) unless write_packet(packet)

            @diagnostic.call(:written, packet.bytesize)
            begin
              reply = @channel.readpartial(REPLY_CAPACITY)
            rescue EOFError
              reply = "".b
            rescue IOError, SystemCallError
              @diagnostic.call(:read, -1)
              @diagnostic.call(:closed, nil)
              return Result.new(:read_failed, -1, "".b)
            end
            @diagnostic.call(:read, reply.bytesize)
            if reply.empty?
              @diagnostic.call(:closed, nil)
              Result.new(:closed, 0, "".b)
            else
              @diagnostic.call(:reply, reply)
              Result.new(:replied, reply.bytesize, reply.b.freeze)
            end
          end
        end

        private

        def write_packet(packet)
          @channel.write(packet) == packet.bytesize
        rescue IOError, SystemCallError
          false
        end
      end
    end
  end
end
