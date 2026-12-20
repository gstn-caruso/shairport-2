require_relative "request_reader"
require_relative "../../pairing/encrypted_stream"

module Shairport2
  module Protocol
    module RTSP
      class Conversation
        BAD_PACKET_RESPONSE = "RTSP/1.0 400 Bad Request\r\nServer: AirTunes/105.1\r\n\r\n".b.freeze

        def initialize(session:, router:, diagnostic: ->(_kind, _detail) {})
          @session = session
          @router = router
          @diagnostic = diagnostic
        end

        def run
          stream = @session.socket
          reader = request_reader(stream)
          until @session.stopped?
            if stream.equal?(@session.socket) && (cipher = @session.control_cipher)
              stream = Pairing::EncryptedStream.new(stream, cipher: cipher, pending_encrypted: reader.take_buffered_bytes)
              reader = request_reader(stream)
            end
            result = reader.read
            case result.status
            when :success
              stream.write(@router.dispatch(result.message).packet)
            when :bad_packet
              stream.write(BAD_PACKET_RESPONSE)
            else
              break
            end
          end
        rescue IOError, SystemCallError, FramingError => error
          @diagnostic.call(:rtsp_error, error) unless @session.stopped?
        ensure
          @session.close
        end

        private

        def request_reader(stream)
          RequestReader.new(stream, stopped: @session.method(:stopped?),
                            stalled: -> { @diagnostic.call(:stalled_request, "RTSP request body stalled") })
        end
      end
    end
  end
end
