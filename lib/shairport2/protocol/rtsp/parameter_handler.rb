require_relative "message"
require_relative "../../volume/airplay_volume"

module Shairport2
  module Protocol
    module RTSP
      ParameterDiagnostics = Data.define(:content, :unrecognized_parameters)

      class ParameterHandler
        def initialize(volume)
          @volume = volume
        end

        def get(request, response)
          level = nil
          if request.body.bytesize == 8 && request.body.start_with?("volume")
            level = @volume.suggested_volume
            response.body = "\r\nvolume: #{format('%.6f', level.value).downcase}\r\n"
          end
          response.status = 200
          level
        end

        def set(request, response)
          type = request.header("Content-Type")
          unknown = []
          response.status = 200
          content = if type.nil?
                      :missing
                    elsif type.start_with?("application/x-dmap-tagged")
                      response.status = 400 unless complete_metadata?(request.body)
                      :metadata
                    elsif type.start_with?("image/")
                      :image
                    elsif type.start_with?("text/parameters")
                      unknown = set_text(request.body)
                      :text
                    else
                      :unknown
                    end
          ParameterDiagnostics.new(content: content, unrecognized_parameters: unknown.freeze)
        end

        private

        def set_text(body)
          lines = body.split(/\r\n|\r|\n/, -1)
          lines.pop if body.end_with?("\r", "\n")
          unknown = []
          lines.each do |line|
            if line.start_with?("volume: ")
              @volume.accept_wire_volume(line.byteslice(8..))
            elsif !line.start_with?("progress: ")
              unknown << line.freeze
            end
          end
          unknown
        end

        def complete_metadata?(body)
          return false if body.bytesize < 8 || body.unpack1("N", offset: 4) != body.bytesize - 8

          offset = 8
          while body.bytesize - offset >= 8
            length = body.unpack1("N", offset: offset + 4)
            offset += 8
            return false if length > body.bytesize - offset

            offset += length
          end
          offset == body.bytesize
        end
      end
    end
  end
end
