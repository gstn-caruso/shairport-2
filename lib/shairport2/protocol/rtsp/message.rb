module Shairport2
  module Protocol
    module RTSP
      Header = Data.define(:name, :value)

      class Headers
        def initialize(entries = [])
          @entries = entries.dup
        end

        def add(name, value)
          return false if @entries.size >= 16

          @entries << Header.new(name: name.b.freeze, value: value.b.freeze)
          true
        end

        def value(name)
          @entries.find { |header| header.name.casecmp?(name) }&.value
        end

        def each(&block)
          @entries.each(&block)
        end

        def entries
          @entries.dup.freeze
        end

        def snapshot
          self.class.new(@entries).freeze
        end

        def freeze
          @entries.freeze
          super
        end
      end

      Request = Data.define(:method, :path, :headers, :body) do
        def initialize(method:, path: "/", headers: Headers.new, body: "")
          super(method: method.b.byteslice(0, 15).freeze, path: path.b.byteslice(0, 255).freeze,
                headers: headers.snapshot, body: body.b.freeze)
        end

        def header(name)
          headers.value(name)
        end
      end

      class FramingError < StandardError
        attr_reader :kind

        def initialize(kind)
          @kind = kind
          super(kind.to_s)
        end
      end

      class Response
        REASONS = { 200 => "OK", 400 => "Bad Request", 403 => "Unauthorized", 404 => "Not Found",
                    451 => "Unavailable", 456 => "Header Field Not Valid for Resource",
                    470 => "Connection Authorization Required", 500 => "Internal Server Error",
                    501 => "Not Implemented" }.freeze
        MAX_PACKET_BYTES = 3072

        attr_accessor :status
        attr_reader :headers, :body

        def initialize(status: 501, body: "")
          @status = status
          @headers = Headers.new
          self.body = body
        end

        def add_header(name, value)
          @headers.add(name, value)
        end

        def header(name)
          @headers.value(name)
        end

        def body=(bytes)
          @body = bytes.b.freeze
        end

        def packet
          data = "RTSP/1.0 #{@status} #{REASONS.fetch(@status, 'Unauthorized')}\r\n".b
          @headers.each do |header|
            data << "#{header.name}: #{header.value}\r\n".b
            raise FramingError.new(:headers_too_long) if data.bytesize >= MAX_PACKET_BYTES
          end
          data << "Content-Length: #{@body.bytesize}\r\n".b
          raise FramingError.new(:length_too_long) if data.bytesize >= MAX_PACKET_BYTES

          data << "\r\n".b << @body
          raise FramingError.new(:body_too_long) if data.bytesize >= MAX_PACKET_BYTES

          data
        end
      end
    end
  end
end
