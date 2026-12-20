require_relative "credentials"
require_relative "srp"

module Shairport2
  module Pairing
    class SetupClient
      Result = Data.define(:shared_secret, :credentials)
      attr_reader :result

      def initialize(device_id: "", password: nil, transient: false, identity: Crypto::Ed25519Key.generate)
        @device_id = HomeKit.device_id(device_id)
        @transient = transient
        @password = password || ("3939" if transient)
        raise ArgumentError, "normal HomeKit setup requires a PIN" unless @password

        @identity = identity
        @result = nil
      end

      def start
        @srp = Srp::Client.new(password: @password)
        @result = nil
        @stage = :await_challenge
        message = HomeKit.state(1).add_byte(:method, 0)
        message.add_byte(:flags, 0x10) if @transient
        message.encode
      end

      def advance(bytes)
        response = HomeKit.parse(bytes)
        case @stage
        when :await_challenge then challenge(response)
        when :await_proof then verify_proof(response)
        when :await_identity then verify_identity(response)
        else raise HomeKit::InvalidRequest, "Unexpected setup response"
        end
      end

      private

      def challenge(response)
        salt, public_key = response[:salt], response[:public_key]
        unless response.byte(:state) == 2 && salt&.bytesize == 16 && public_key
          raise HomeKit::InvalidRequest, "Setup response 1: Missing or invalid salt/public key"
        end
        proof = @srp.challenge(salt, public_key)
        raise HomeKit::AuthenticationFailed, "Setup response 1: Invalid SRP peer" unless proof

        @stage = :await_proof
        HomeKit.encode(HomeKit.state(3).add(:public_key, @srp.public_key).add(:proof, proof))
      end

      def verify_proof(response)
        proof = response[:proof]
        unless response.byte(:state) == 4 && proof&.bytesize == 64 && @srp.verify(proof)
          raise HomeKit::AuthenticationFailed, "Setup response 2: Server authentication failed"
        end
        if @transient
          @result = Result.new(@srp.shared_secret, nil)
          @stage = :complete
          return nil
        end
        secret = @srp.shared_secret
        controller = HomeKit.derive(secret, "Pair-Setup-Controller-Sign")
        identity = HomeKit.identity_payload(@identity, @device_id, controller, @identity.public_key, include_public_key: true)
        @stage = :await_identity
        HomeKit.encode(HomeKit.state(5).add(:encrypted_data, HomeKit.encrypt(secret, "Pair-Setup-Encrypt", "PS-Msg05", identity)))
      end

      def verify_identity(response)
        encrypted = response[:encrypted_data]
        unless response.byte(:state) == 6 && encrypted && encrypted.bytesize >= Crypto::TAG_SIZE
          raise HomeKit::InvalidRequest, "Setup response 3: Missing or invalid encrypted data"
        end
        secret = @srp.shared_secret
        plaintext = HomeKit.decrypt(secret, "Pair-Setup-Encrypt", "PS-Msg06", encrypted)
        raise HomeKit::AuthenticationFailed, "Setup response 3: Decryption error" unless plaintext

        identity = HomeKit.parse(plaintext)
        id, pk, signature = identity[:identifier], identity[:public_key], identity[:signature]
        unless id && id.bytesize <= HomeKit::MAX_DEVICE_ID_SIZE && pk&.bytesize == Crypto::KEY_SIZE && signature&.bytesize == Crypto::SIGNATURE_SIZE
          raise HomeKit::InvalidRequest, "Setup response 3: Missing/invalid identifier, public key or signature"
        end
        accessory = HomeKit.derive(secret, "Pair-Setup-Accessory-Sign")
        unless Crypto::Ed25519Key.verify(public_key: pk, signature: signature, message: accessory + id + pk)
          raise HomeKit::AuthenticationFailed, "Setup response 3: Invalid signature"
        end
        @result = Result.new(nil, Credentials.new(@device_id, @identity, id, pk))
        @stage = :complete
        nil
      end
    end
  end
end
