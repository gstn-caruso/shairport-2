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

module Shairport2
  module Pairing
    class ChannelCipher
      MAX_BLOCK_SIZE = 0x400
      TAG_SIZE = Crypto::TAG_SIZE
      MAX_COUNTER = (1 << 64) - 1
      AuthenticationError = Class.new(IOError)
      Decryption = Data.define(:plaintext, :consumed)
      CHANNEL_KEYS = {
        control: ["Control-Salt", "Control-Write-Encryption-Key", "Control-Read-Encryption-Key"],
        event: ["Events-Salt", "Events-Read-Encryption-Key", "Events-Write-Encryption-Key"],
        data: ["DataStream-Salt", "DataStream-Output-Encryption-Key", "DataStream-Input-Encryption-Key"]
      }.freeze

      def initialize(secret:, role:, channel:, salt_suffix: "")
        raise ArgumentError, "unknown channel role" unless %i[client server].include?(role)

        salt, write_info, read_info = CHANNEL_KEYS.fetch(channel)
        write_info, read_info = read_info, write_info if role == :server
        salt = (salt + salt_suffix).byteslice(0, 255)
        @write_key = Crypto.hkdf_sha512(secret: secret, salt: salt, info: write_info)
        @read_key = Crypto.hkdf_sha512(secret: secret, salt: salt, info: read_info)
        @encryption_counter = @decryption_counter = 0
        @encrypt_mutex = Mutex.new
        @decrypt_mutex = Mutex.new
      end

      def encrypt(plaintext)
        raise IOError, "cannot encrypt an empty plaintext" if plaintext.empty?

        @encrypt_mutex.synchronize do
          counter = @encryption_counter
          wire = "".b
          offset = 0
          while offset < plaintext.bytesize
            block = plaintext.byteslice(offset, MAX_BLOCK_SIZE)
            header = [block.bytesize].pack("v")
            wire << header << Crypto.chacha20_poly1305_encrypt(key: @write_key, nonce: nonce(counter),
                                                                plaintext: block, aad: header)
            counter += 1
            offset += block.bytesize
          end
          @encryption_counter = counter
          wire
        end
      end

      def decrypt_available(wire)
        @decrypt_mutex.synchronize do
          counter = @decryption_counter
          plaintext = "".b
          offset = 0
          while wire.bytesize - offset >= 2
            header = wire.byteslice(offset, 2)
            block_size = header.unpack1("v") + TAG_SIZE
            break if wire.bytesize - offset < 2 + block_size

            encrypted = wire.byteslice(offset + 2, block_size)
            block = Crypto.chacha20_poly1305_decrypt(key: @read_key, nonce: nonce(counter),
                                                     encrypted: encrypted, aad: header)
            raise AuthenticationError, "Decryption with chacha poly1305 failed" unless block

            plaintext << block
            counter += 1
            offset += 2 + block_size
          end
          @decryption_counter = counter
          Decryption.new(plaintext, offset)
        end
      end

      private

      def nonce(counter)
        raise IOError, "encrypted channel nonce exhausted" if counter > MAX_COUNTER

        "\0".b * 4 + [counter].pack("Q<")
      end
    end
  end
end
