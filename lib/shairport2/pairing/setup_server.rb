# Adaption of ap2-sender by ViktoriiaKh:
#    <https://github.com/ViktoriiaKh/ap2-sender>
#
# To test, it is useful to try with this receiver:
#    <https://github.com/ckdo/airplay2-receiver>
#
# The Secure Remote Password 6a implementation is adapted from:
#  - Tom Cocagne
#    <https://github.com/cocagne/csrp>
#
# TLV helpers are adapted from ESP homekit:
#    <https://github.com/maximkulkin/esp-homekit>
#
# The MIT License (MIT)
#
# Permission is hereby granted, free of charge, to any person obtaining a copy of
# this software and associated documentation files (the "Software"), to deal in
# the Software without restriction, including without limitation the rights to
# use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
# of the Software, and to permit persons to whom the Software is furnished to do
# so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
#

require_relative "home_kit"
require_relative "srp"

module Shairport2
  module Pairing
    class SetupServer
      Result = Data.define(:shared_secret, :peer_identifier, :peer_public_key)
      attr_reader :result

      def initialize(device_id:, password: nil, on_pair: nil)
        @device_id = HomeKit.device_id(device_id)
        @identity = Crypto::Ed25519Key.for_device_id(@device_id)
        @password = password || "3939"
        @on_pair = on_pair
        @stage = :await_start
        @result = nil
      end

      def exchange(bytes)
        message = HomeKit.parse(bytes)
        case message.byte(:state)
        when 1 then start(message)
        when 3 then verify_proof(message)
        when 5 then verify_identity(message)
        else raise HomeKit::InvalidRequest, "Setup: Unsupported state"
        end
      end

      private

      def start(message)
        unless message.byte(:method) == 0
          raise HomeKit::InvalidRequest, "Setup request 1: Missing or unexpected pairing method in TLV"
        end

        @transient = message.byte(:flags) == 0x10
        @srp = Srp::Server.new(password: @password)
        @result = nil
        @stage = :await_proof
        HomeKit.encode(HomeKit.state(2).add(:salt, @srp.salt).add(:public_key, @srp.public_key))
      end

      def verify_proof(message)
        raise HomeKit::InvalidRequest, "Setup request 2: No initial challenge" unless @stage == :await_proof

        public_key = message[:public_key]
        proof = message[:proof]
        unless public_key && public_key.bytesize <= Srp::WIDTH
          raise HomeKit::InvalidRequest, "Setup request 2: Missing or invalid public key"
        end
        raise HomeKit::InvalidRequest, "Setup request 2: Missing or invalid proof" unless proof&.bytesize == 64

        response = @srp.verify(public_key, proof)
        unless response
          @stage = :failed
          return HomeKit.auth_failure(4)
        end
        if @transient
          @result = Result.new(@srp.shared_secret, nil, nil)
          @stage = :complete
        else
          @stage = :await_identity
        end
        HomeKit.encode(HomeKit.state(4).add(:proof, response))
      end

      def verify_identity(message)
        unless @stage == :await_identity && @srp.shared_secret
          raise HomeKit::InvalidRequest, "Setup request 3: No valid session key"
        end
        secret = @srp.shared_secret
        encrypted = message[:encrypted_data]
        raise HomeKit::InvalidRequest, "Setup request 3: Missing or invalid encrypted data" unless encrypted && encrypted.bytesize >= Crypto::TAG_SIZE

        plaintext = HomeKit.decrypt(secret, "Pair-Setup-Encrypt", "PS-Msg05", encrypted)
        raise HomeKit::InvalidRequest, "Setup request 3: Decryption error" unless plaintext

        identity = HomeKit.parse(plaintext)
        id, pk, signature = identity[:identifier], identity[:public_key], identity[:signature]
        unless id && id.bytesize <= HomeKit::MAX_DEVICE_ID_SIZE && pk&.bytesize == Crypto::KEY_SIZE && signature&.bytesize == Crypto::SIGNATURE_SIZE
          raise HomeKit::InvalidRequest, "Setup request 3: Missing/invalid device ID, public key or signature"
        end
        controller = HomeKit.derive(secret, "Pair-Setup-Controller-Sign")
        unless Crypto::Ed25519Key.verify(public_key: pk, signature: signature, message: controller + id + pk)
          @stage = :failed
          return HomeKit.auth_failure(6)
        end
        accessory = HomeKit.derive(secret, "Pair-Setup-Accessory-Sign")
        signed_identity = HomeKit.identity_payload(@identity, @device_id, accessory, @identity.public_key, include_public_key: true)
        encrypted_response = HomeKit.encrypt(secret, "Pair-Setup-Encrypt", "PS-Msg06", signed_identity)
        response = HomeKit.encode(HomeKit.state(6).add(:encrypted_data, encrypted_response))
        @on_pair&.call(id, pk)
        @result = Result.new(nil, id, pk)
        @stage = :complete
        response
      end
    end
  end
end
