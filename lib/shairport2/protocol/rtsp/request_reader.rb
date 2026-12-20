require_relative "message"

module Shairport2
  module Protocol
    module RTSP
      ReadResult = Data.define(:status, :message, :phase, :error)

      class RequestReader
        HEADER_BUFFER_BYTES = 4096
        MAX_READ_BYTES = 65_536
        STALL_WARNING_NS = 15_000_000_000

        class Failure < StandardError
          attr_reader :status, :phase, :error

          def initialize(status, phase, error = nil)
            super(status.to_s)
            @status = status
            @phase = phase
            @error = error
          end
        end

        def initialize(input, stopped: -> { false }, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond) },
                       stalled: -> {})
          @input = input
          @stopped = stopped
          @clock = clock
          @stalled = stalled
          @buffer = +"".b
          @skip_line_feed = false
        end

        def read
          @phase = :headers
          method, path, headers, length = read_headers
          @phase = :body
          body = read_body(length)
          message = Request.new(method: method, path: path, headers: headers, body: body)
          ReadResult.new(status: :success, message: message, phase: nil, error: nil)
        rescue Failure => failure
          @buffer.clear
          ReadResult.new(status: failure.status, message: nil, phase: failure.phase, error: failure.error)
        rescue NoMemoryError => error
          @buffer.clear
          ReadResult.new(status: :allocation_failure, message: nil, phase: @phase, error: error)
        end

        def take_buffered_bytes
          consume_line_feed
          bytes = @buffer
          @buffer = +"".b
          @skip_line_feed = false
          bytes
        end

        private

        def read_headers
          method = path = nil
          headers = Headers.new
          buffered = !@buffer.empty?
          loop do
            check_stopped
            receive(HEADER_BUFFER_BYTES - @buffer.bytesize) unless buffered
            buffered = false
            while (line = extract_line)
              if method.nil?
                method, path = parse_request_line(line)
              elsif line.empty?
                length = content_length(headers.value("Content-Length"))
                return [method, path, headers, length] if length >= 0
              else
                separator = line.index(": ")
                fail_read(:bad_packet) unless separator

                headers.add(line.byteslice(0, separator), line.byteslice(separator + 2..))
              end
            end
          end
        end

        def parse_request_line(line)
          method, path, version = line.split(/ +/).reject(&:empty?).first(3)
          fail_read(:bad_packet) unless method && path && ["RTSP/1.0", "HTTP/1.1"].include?(version)

          [method, path]
        end

        def content_length(value)
          match = value&.match(/\A\s*([+-]?\d+)/)
          length = match ? match[1].to_i : 0
          fail_read(:bad_packet) unless length.between?(-(2**31), 2**31 - 1)

          length
        end

        def extract_line
          consume_line_feed
          delimiter = @buffer.index(/[\r\n]/)
          return unless delimiter

          consumed = delimiter + 1
          carriage_return = @buffer.getbyte(delimiter) == 13
          consumed += 1 if carriage_return && @buffer.getbyte(consumed) == 10
          @skip_line_feed = carriage_return && consumed == delimiter + 1
          line = @buffer.slice!(0, consumed).byteslice(0, delimiter)
          line.byteslice(0, line.index("\0") || line.bytesize)
        end

        def consume_line_feed
          return unless @skip_line_feed && !@buffer.empty?

          @buffer.slice!(0, 1) if @buffer.getbyte(0) == 10
          @skip_line_feed = false
        end

        def read_body(length)
          consume_line_feed
          return "".b if length.zero?

          deadline = @clock.call + STALL_WARNING_NS
          warned = false
          while @buffer.bytesize < length
            if !warned && @clock.call > deadline
              @stalled.call
              warned = true
            end
            check_stopped
            receive([length - @buffer.bytesize, MAX_READ_BYTES].min)
          end
          @buffer.slice!(0, length)
        end

        def check_stopped
          fail_read(:shutdown) if @stopped.call
        end

        def receive(count)
          fail_read(:channel_closed) if count <= 0

          bytes = @input.readpartial(count)
          fail_read(:channel_closed) if bytes.empty?

          @buffer << bytes.b
          consume_line_feed
        rescue EOFError => error
          fail_read(:channel_closed, error)
        rescue Errno::ETIMEDOUT => error
          fail_read(:shutdown, error)
        rescue IOError, SystemCallError => error
          fail_read(:read_error, error)
        end

        def fail_read(status, error = nil)
          raise Failure.new(status, @phase, error)
        end
      end
    end
  end
end
