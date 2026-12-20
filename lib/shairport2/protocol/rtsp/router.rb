require_relative "message"
require_relative "parameter_handler"
require_relative "../ap2/property_list"

module Shairport2
  module Protocol
    module RTSP
      class Router
        PUBLIC_METHODS = "OPTIONS, SETUP, RECORD, FLUSH, FLUSHBUFFERED, TEARDOWN, " \
                         "GET_PARAMETER, SET_PARAMETER, POST, GET, SETPEERS, SETPEERSX, SETRATEANCHORTI, SETRATE".freeze
        PLIST_TYPE = "application/x-apple-binary-plist"
        OCTET_TYPE = "application/octet-stream"
        UINT32_MASK = (1 << 32) - 1
        UINT64_MASK = (1 << 64) - 1

        def initialize(session:, information:, source_version:)
          @session = session
          @information = information
          @parameters = ParameterHandler.new(session)
          @server = "AirTunes/#{source_version}"
        end

        def dispatch(request)
          response = Response.new
          cseq = request.header("CSeq")
          response.add_header("CSeq", cseq) if cseq
          response.add_header("Server", @server)
          case request.method
          when "OPTIONS"
            response.status = 200
            response.add_header("Public", PUBLIC_METHODS)
          when "SETUP" then setup(request, response)
          when "RECORD"
            response.status = 200
            response.add_header("Audio-Latency", "0")
          when "FLUSH" then flush(request, response)
          when "FLUSHBUFFERED" then flush_buffered(request, response)
          when "TEARDOWN" then teardown(request, response)
          when "GET_PARAMETER" then @parameters.get(request, response)
          when "SET_PARAMETER" then @parameters.set(request, response)
          when "GET" then get(request, response)
          when "POST" then post(request, response)
          when "SETPEERS", "SETPEERSX" then response.status = 200
          when "SETRATEANCHORTI" then set_rate_anchor(request, response)
          end
          response
        end

        private

        def dictionary(body)
          result = AP2::PropertyList.load(body)
          result if result.is_a?(Hash)
        rescue AP2::PropertyList::ParseError
          nil
        end

        def plist_response(response, value)
          response.body = AP2::PropertyList.dump(value)
          response.add_header("Content-Type", PLIST_TYPE)
        end

        def binary_response(response, body)
          return unless body

          response.body = body
          response.add_header("Content-Type", OCTET_TYPE)
        end

        def setup(request, response)
          plist = dictionary(request.body)
          return unless plist

          status, body = @session.setup(plist, request)
          response.status = status
          plist_response(response, body) if body && status == 200
        end

        def teardown(request, response)
          plist = dictionary(request.body)
          if plist&.key?("streams")
            @session.stop_playback
          elsif plist
            response.add_header("Connection", "close")
            @session.close_after_response
          end
          response.status = 200
        end

        def flush(request, response)
          response.status = 451
          return unless @session.principal?

          timestamp = request.header("RTP-Info")&.match(/rtptime=\s*([+-]?\d+)/)&.[](1).to_i
          # The native uatoi uses atoll followed by an unsigned 32-bit cast.
          timestamp = timestamp.clamp(-(1 << 63), (1 << 63) - 1) & UINT32_MASK
          @session.flush(timestamp)
          response.status = 200
        end

        def flush_buffered(request, response)
          plist = dictionary(request.body)
          if plist
            deferred = plist.key?("flushFromSeq")
            @session.flush_buffered(until_sequence: uint(plist["flushUntilSeq"]) & UINT32_MASK,
                                    until_timestamp: uint(plist["flushUntilTS"]) & UINT32_MASK,
                                    from_sequence: deferred ? uint(plist["flushFromSeq"]) & UINT32_MASK : nil,
                                    from_timestamp: deferred ? uint(plist["flushFromTS"]) & UINT32_MASK : nil)
          end
          response.status = 200
        end

        def set_rate_anchor(request, response)
          plist = dictionary(request.body)
          if plist&.key?("networkTimeSecs")
            nanoseconds = uint(plist["networkTimeSecs"]) * 1_000_000_000
            nanoseconds += ((uint(plist["networkTimeFrac"]) >> 32) * 1_000_000_000) >> 32
            @session.update_anchor(clock_id: plist.key?("networkTimeTimelineID") ? uint(plist["networkTimeTimelineID"]) : nil,
                                   timestamp: uint(plist["rtpTime"]) & UINT32_MASK, time_ns: nanoseconds & UINT64_MASK)
          end
          @session.change_rate(uint(plist["rate"])) if plist&.key?("rate")
          response.status = 200
        end

        def uint(value)
          value.is_a?(Integer) ? value & UINT64_MASK : 0
        end

        def get(request, response)
          return unless request.path == "/info"

          if request.body.start_with?("bplist00")
            @session.remember_remote(request)
            qualifier = dictionary(request.body)&.fetch("qualifier", nil)
            first = qualifier.first if qualifier.is_a?(Array)
            unless first.is_a?(String) && first.encoding != Encoding::BINARY
              response.status = 400
              return
            end
          end
          plist_response(response, @information.info(@session))
          response.status = 200
        end

        def post(request, response)
          response.status = 200
          case request.path
          when "/pair-setup", "/pair-verify"
            remember_client(request)
            reply = request.path == "/pair-setup" ? @session.pair_setup(request.body) : @session.pair_verify(request.body)
            response.status = reply.status
            binary_response(response, reply.body)
          when "/pair-add", "/pair-remove", "/pair-list"
            remember_client(request)
            body = @session.pair_management(request.path.delete_prefix("/pair-").to_sym, request.body)
            response.status = 451 unless body
            binary_response(response, body)
          when "/pair-pin-start"
            remember_client(request)
          when "/fp-setup"
            remember_client(request)
            binary_response(response, @session.fairplay_setup(request.body) || "".b)
          when "/configure" then plist_response(response, @information.configure(dictionary(request.body)))
          when "/feedback"
            feedback = @information.feedback
            plist_response(response, feedback) if feedback
          when "/command", "/audioMode" then nil
          else response.status = 501
          end
        end

        def remember_client(request)
          name = request.header("X-Apple-Client-Name")
          @session.client_name = name if name
        end
      end
    end
  end
end
