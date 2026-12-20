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

require_relative "crypto"
require_relative "tlv"

module Shairport2
  module Pairing
    module HomeKit
      InvalidRequest = Class.new(StandardError)
      AuthenticationFailed = Class.new(StandardError)
      MAX_DEVICE_ID_SIZE = 63
      MAX_MESSAGE_SIZE = 4096

      def self.parse(bytes)
        message = Tlv.parse(bytes)
        error = message[:error]
        if error && !error.empty?
          raise InvalidRequest, "Device returned a pairing error (#{error.getbyte(0)})"
        end
        message
      rescue Tlv::ParseError
        raise InvalidRequest, "Could not parse TLV"
      end

      def self.state(number) = Tlv.new.add_byte(:state, number)
      def self.auth_failure(number) = state(number).add_byte(:error, 2).encode

      def self.encode(message)
        bytes = message.encode
        raise InvalidRequest, "pairing response exceeds #{MAX_MESSAGE_SIZE} bytes" if bytes.bytesize > MAX_MESSAGE_SIZE

        bytes
      end

      def self.device_id(id)
        unless id && id.bytesize <= MAX_DEVICE_ID_SIZE && !id.include?("\0")
          raise ArgumentError, "invalid pairing device identifier"
        end
        id.b.freeze
      end

      def self.derive(secret, purpose)
        Crypto.hkdf_sha512(secret: secret, salt: "#{purpose}-Salt", info: "#{purpose}-Info")
      end

      def self.encrypt(secret, purpose, message, plaintext)
        Crypto.chacha20_poly1305_encrypt(key: derive(secret, purpose), nonce: "\0".b * 4 + message,
                                         plaintext: plaintext)
      end

      def self.decrypt(secret, purpose, message, encrypted)
        Crypto.chacha20_poly1305_decrypt(key: derive(secret, purpose), nonce: "\0".b * 4 + message,
                                         encrypted: encrypted)
      end

      def self.identity_payload(key, id, left, right, include_public_key: false)
        signature = key.sign(left + id + right)
        message = Tlv.new.add(:identifier, id).add(:signature, signature)
        message.add(:public_key, key.public_key) if include_public_key
        message.encode
      end
    end
  end
end
