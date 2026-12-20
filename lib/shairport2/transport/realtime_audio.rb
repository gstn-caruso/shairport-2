require_relative "transport_error"
require_relative "../pairing/crypto"

module Shairport2
  module Transport
    AuthenticatedRealtimeAudio = Data.define(:sequence, :timestamp, :plaintext)

    module RealtimeEncryptedAudio
      def self.decode(wire, key)
        raise TransportError.new(:too_short) if wire.bytesize < 34
        raise TransportError.new(:too_large) if wire.bytesize > 4094
        raise TransportError.new(:missing_key) if key.empty?
        raise TransportError.new(:invalid_key_size) unless key.bytesize == 32

        sequence, timestamp = wire.unpack("nN")
        nonce = "\0".b * 4 + wire.byteslice(-8, 8)
        plaintext = Pairing::Crypto.chacha20_poly1305_decrypt(key: key, nonce: nonce,
          encrypted: wire.byteslice(10, wire.bytesize - 18), aad: wire.byteslice(2, 8))
        raise TransportError.new(:authentication_failed) unless plaintext

        AuthenticatedRealtimeAudio.new(sequence, timestamp, plaintext.freeze)
      end
    end

    RealtimeReceiveOutcome = Data.define(:kind, :error_code, :rejection, :audio)

    class RealUdpIngress
      def initialize(drop_fraction: 0.0, random: -> { Random.rand })
        @drop_fraction = drop_fraction
        @random = random
      end

      def handle(bytes, key:, error_code: 0)
        return RealtimeReceiveOutcome.new(:read_error, error_code, nil, nil) unless error_code.zero?
        return RealtimeReceiveOutcome.new(:short_packet, 0, nil, nil) if bytes.bytesize <= 36
        if !@drop_fraction.zero? && !(@random.call > @drop_fraction)
          return RealtimeReceiveOutcome.new(:dropped, 0, nil, nil)
        end

        audio = RealtimeEncryptedAudio.decode(bytes.byteslice(2..), key)
        RealtimeReceiveOutcome.new(:audio, 0, nil, audio)
      rescue TransportError => error
        RealtimeReceiveOutcome.new(:rejected, 0, error.kind, nil)
      end
    end
  end
end
