require_relative "transport_error"
require_relative "../pairing/crypto"

module Shairport2
  module Transport
    class BufferedAudioBlock
      MINIMUM_SIZE = 36
      MAXIMUM_SIZE = 16_384
      attr_reader :sequence, :timestamp, :ssrc

      def self.parse(wire)
        unless (MINIMUM_SIZE..MAXIMUM_SIZE).cover?(wire.bytesize)
          raise TransportError.new(:invalid_size)
        end

        new(wire)
      end

      def initialize(wire)
        @wire = wire.b.dup.freeze
        sequence, @timestamp, @ssrc = @wire.unpack("N3")
        @sequence = sequence & 0x7fffff
      end
      private_class_method :new

      def prepare(codec:, key:, input_rate:, aac_channel_configuration: 2)
        raise TransportError.new(:missing_key) if key.empty?
        raise TransportError.new(:invalid_key_size) unless key.bytesize == 32

        nonce = "\0".b * 4 + @wire.byteslice(-8, 8)
        plaintext = Pairing::Crypto.chacha20_poly1305_decrypt(key: key, nonce: nonce,
          encrypted: @wire.byteslice(12, @wire.bytesize - 20), aad: @wire.byteslice(4, 8))
        raise TransportError.new(:authentication_failed) unless plaintext
        raise TransportError.new(:empty_plaintext) if plaintext.empty?

        return plaintext.freeze unless codec == :aac

        (adts_header(plaintext.bytesize, input_rate, aac_channel_configuration) + plaintext).freeze
      end

      private

      def adts_header(payload_size, rate, channels)
        frequency_index = rate == 48_000 ? 3 : 4
        size = payload_size + 7
        [0xff, 0xf9, (1 << 6) + (frequency_index << 2) + (channels >> 2),
         ((channels & 3) << 6) + (size >> 11), (size & 0x7ff) >> 3,
         ((size & 7) << 5) + 0x1f, 0xfc].pack("C*")
      end
    end
  end
end
