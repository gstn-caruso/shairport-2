require_relative "home_kit"

module Shairport2
  module Pairing
    class Credentials < Data.define(:device_id, :identity, :server_identifier, :server_public_key)
      def self.import(hex, device_id:)
        unless [128, 192].include?(hex.bytesize) && /\A[0-9a-fA-F]+\z/.match?(hex)
          raise ArgumentError, "invalid exported HomeKit credentials"
        end
        bytes = [hex].pack("H*")
        identity = Crypto::Ed25519Key.from_exported_key(bytes.byteslice(0, 64))
        public_key = bytes.bytesize == 96 ? bytes.byteslice(64, 32).freeze : nil
        new(HomeKit.device_id(device_id), identity, nil, public_key)
      end

      def export
        (identity.export_private_key + (server_public_key || "".b)).unpack1("H*")
      end
    end
  end
end
