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

module Shairport2
  module Pairing
    class VerifyServer
      attr_reader :shared_secret

      def initialize(device_id:, directory: nil)
        @device_id = HomeKit.device_id(device_id)
        @identity = Crypto::Ed25519Key.for_device_id(@device_id)
        @directory = directory
        @stage = :await_start
        @shared_secret = nil
      end

      def exchange(bytes)
        message = HomeKit.parse(bytes)
        case message.byte(:state)
        when 1 then start(message)
        when 3 then finish(message)
        else raise HomeKit::InvalidRequest, "Verify: Unsupported state"
        end
      end

      private

      def start(message)
        peer = message[:public_key]
        raise HomeKit::InvalidRequest, "Verify request 1: Missing or invalid public_key" unless peer&.bytesize == Crypto::KEY_SIZE

        @ephemeral = Crypto::X25519Key.generate
        @peer = peer
        @secret = @ephemeral.shared_secret(peer)
        @shared_secret = nil
        raise HomeKit::InvalidRequest, "Verify response 1: Error generating shared secret" unless @secret

        identity = HomeKit.identity_payload(@identity, @device_id, @ephemeral.public_key, peer)
        encrypted = HomeKit.encrypt(@secret, "Pair-Verify-Encrypt", "PV-Msg02", identity)
        @stage = :await_identity
        HomeKit.encode(HomeKit.state(2).add(:public_key, @ephemeral.public_key).add(:encrypted_data, encrypted))
      end

      def finish(message)
        raise HomeKit::InvalidRequest, "Verify request 2: No valid session key" unless @stage == :await_identity && @secret

        encrypted = message[:encrypted_data]
        unless encrypted && encrypted.bytesize >= Crypto::TAG_SIZE
          raise HomeKit::InvalidRequest, "Verify request 2: Missing or invalid encrypted data"
        end
        plaintext = HomeKit.decrypt(@secret, "Pair-Verify-Encrypt", "PV-Msg03", encrypted)
        raise HomeKit::InvalidRequest, "Verify request 2: Decryption error" unless plaintext

        identity = HomeKit.parse(plaintext)
        id, signature = identity[:identifier], identity[:signature]
        unless id && signature&.bytesize == Crypto::SIGNATURE_SIZE
          raise HomeKit::InvalidRequest, "Verify request 2: Missing identifier or signature"
        end
        if @directory
          raise HomeKit::InvalidRequest, "Verify request 2: Device ID from peer is too long" if id.bytesize > HomeKit::MAX_DEVICE_ID_SIZE

          pk = @directory.lookup(id)
          unless pk && Crypto::Ed25519Key.verify(public_key: pk, signature: signature, message: @peer + id + @ephemeral.public_key)
            @stage = :failed
            return HomeKit.auth_failure(4)
          end
        end
        @shared_secret = @secret.freeze
        @stage = :complete
        HomeKit.state(4).encode
      end
    end
  end
end
