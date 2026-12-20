require_relative "channel_cipher"

module Shairport2
  module Pairing
    class EncryptedStream
      INPUT_CHUNK_SIZE = 4096

      def initialize(io, cipher:, pending_encrypted: "".b)
        @io = io
        @cipher = cipher
        @encrypted = pending_encrypted.b
        @plaintext = "".b
        @read_mutex = Mutex.new
        @write_mutex = Mutex.new
      end

      def readpartial(maximum)
        raise ArgumentError, "negative read length" if maximum.negative?
        return "".b if maximum.zero?

        @read_mutex.synchronize do
          fill_plaintext while @plaintext.empty?
          length = [maximum, @plaintext.bytesize].min
          result = @plaintext.byteslice(0, length)
          @plaintext = @plaintext.byteslice(length..)
          result
        end
      end

      def write(bytes)
        return 0 if bytes.empty?

        @write_mutex.synchronize do
          wire = @cipher.encrypt(bytes)
          offset = 0
          while offset < wire.bytesize
            written = @io.write(wire.byteslice(offset..))
            raise IOError, "encrypted stream write made no progress" unless written.positive?

            offset += written
          end
          bytes.bytesize
        end
      end

      def close = @io.close
      def closed? = @io.closed?

      private

      def fill_plaintext
        if @encrypted.bytesize >= 2
          result = @cipher.decrypt_available(@encrypted)
          @encrypted = @encrypted.byteslice(result.consumed..)
          @plaintext << result.plaintext
          return unless @plaintext.empty?
        end

        chunk = @io.readpartial(INPUT_CHUNK_SIZE)
        raise EOFError if chunk.empty?
        # A new one-byte length fragment was rejected by the reference channel.
        if @encrypted.empty? && chunk.bytesize == 1
          @encrypted << chunk
          raise IOError, "incomplete encrypted length header"
        end

        @encrypted << chunk
      end
    end
  end
end
