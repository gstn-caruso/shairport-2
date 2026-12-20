require_relative "credentials"

module Shairport2
  module Pairing
    class VerifyClient
      attr_reader :shared_secret

      def initialize(credentials:)
        @credentials = credentials
        @shared_secret = nil
      end

      def start
        @ephemeral = Crypto::X25519Key.generate
        @shared_secret = @candidate_secret = nil
        @stage = :await_identity
        HomeKit.state(1).add(:public_key, @ephemeral.public_key).encode
      end

      def advance(bytes)
        response = HomeKit.parse(bytes)
        case @stage
        when :await_identity then verify_identity(response)
        when :await_complete
          raise HomeKit::InvalidRequest, "Unexpected verify response state" unless response.byte(:state) == 4

          @shared_secret = @candidate_secret.freeze
          @stage = :complete
          nil
        else raise HomeKit::InvalidRequest, "Unexpected verify response"
        end
      end

      private

      def verify_identity(response)
        public_key, encrypted = response[:public_key], response[:encrypted_data]
        unless response.byte(:state) == 2 && public_key&.bytesize == Crypto::KEY_SIZE && encrypted && encrypted.bytesize >= Crypto::TAG_SIZE
          raise HomeKit::InvalidRequest, "Verify response 1: Missing or invalid public key/encrypted data"
        end
        secret = @ephemeral.shared_secret(public_key)
        raise HomeKit::AuthenticationFailed, "Verify response 1: Invalid peer public key" unless secret

        plaintext = HomeKit.decrypt(secret, "Pair-Verify-Encrypt", "PV-Msg02", encrypted)
        raise HomeKit::AuthenticationFailed, "Verify response 1: Decryption error" unless plaintext

        identity = HomeKit.parse(plaintext)
        id, signature = identity[:identifier], identity[:signature]
        unless id && signature&.bytesize == Crypto::SIGNATURE_SIZE
          raise HomeKit::InvalidRequest, "Verify response 1: Missing device ID or signature"
        end
        key = @credentials.server_public_key
        if key && !Crypto::Ed25519Key.verify(public_key: key, signature: signature, message: public_key + id + @ephemeral.public_key)
          raise HomeKit::AuthenticationFailed, "Verify response 1: Invalid signature"
        end
        signed = HomeKit.identity_payload(@credentials.identity, @credentials.device_id, @ephemeral.public_key, public_key)
        @candidate_secret = secret
        @stage = :await_complete
        HomeKit.encode(HomeKit.state(3).add(:encrypted_data, HomeKit.encrypt(secret, "Pair-Verify-Encrypt", "PV-Msg03", signed)))
      end
    end
  end
end
