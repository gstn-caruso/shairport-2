#
# The Secure Remote Password 6a implementation is adapted from:
#  - Tom Cocagne
#    <https://github.com/cocagne/csrp>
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

require_relative "credentials"
require_relative "srp"
require_relative "../protocol/ap2/property_list"

module Shairport2
  module Pairing
    module Fruit
      USERNAME = "12:34:56:78:90:AB".freeze
      Plist = Protocol::AP2::PropertyList

      def self.key_and_iv(secret, purpose)
        key = OpenSSL::Digest.digest("SHA512", "Pair-#{purpose}-AES-Key" + secret).byteslice(0, 16)
        iv = OpenSSL::Digest.digest("SHA512", "Pair-#{purpose}-AES-IV" + secret).byteslice(0, 16)
        [key, iv]
      end

      def self.setup_key_and_iv(secret)
        key, iv = key_and_iv(secret, "Setup")
        iv.setbyte(15, (iv.getbyte(15) + 1) & 0xff)
        [key, iv]
      end

      def self.encrypt_gcm(key, iv, plaintext)
        cipher = gcm_cipher(key, iv, encrypt: true)
        ciphertext = cipher.update(plaintext) + cipher.final
        [ciphertext, cipher.auth_tag(16)]
      end

      def self.decrypt_gcm(key, iv, ciphertext, tag)
        cipher = gcm_cipher(key, iv, encrypt: false)
        cipher.auth_tag = tag
        cipher.auth_data = "".b
        cipher.update(ciphertext) + cipher.final
      rescue OpenSSL::Cipher::CipherError
        nil
      end

      def self.gcm_cipher(key, iv, encrypt:)
        cipher = OpenSSL::Cipher.new("aes-128-gcm")
        encrypt ? cipher.encrypt : cipher.decrypt
        cipher.key = key
        cipher.iv_len = 16
        cipher.iv = iv
        cipher.auth_data = "".b if encrypt
        cipher
      end
      private_class_method :gcm_cipher

      def self.ctr_transform(key, iv, plaintext)
        cipher = OpenSSL::Cipher.new("aes-128-ctr")
        cipher.encrypt
        cipher.key = key
        cipher.iv = iv
        cipher.update(plaintext) + cipher.final
      end

      class SetupClient
        attr_reader :credentials

        def initialize(password:, identity: Crypto::Ed25519Key.generate)
          raise ArgumentError, "Fruit pairing requires a PIN" unless password

          @password = password
          @identity = identity
        end

        def start
          @srp = Srp::Client.new(password: @password, group: Srp::FRUIT)
          @stage = :await_challenge
          @credentials = nil
          Plist.dump({ "method" => "pin", "user" => USERNAME })
        end

        def advance(bytes)
          raise HomeKit::InvalidRequest, "Expected Fruit binary plist" unless bytes.start_with?("bplist00")

          response = Plist.load(bytes)
          raise HomeKit::InvalidRequest, "Expected Fruit pairing dictionary" unless response.is_a?(Hash)

          case @stage
          when :await_challenge then challenge(response)
          when :await_proof then verify_proof(response)
          when :await_identity then finish(response)
          else raise HomeKit::InvalidRequest, "Unexpected Fruit setup response"
          end
        rescue Plist::ParseError => error
          raise HomeKit::InvalidRequest, error.message
        end

        private

        def challenge(response)
          salt, pk = response["salt"], response["pk"]
          raise HomeKit::InvalidRequest, "Setup response 1: Missing pk or salt" unless data?(salt) && data?(pk)

          proof = @srp.challenge(salt, pk)
          raise HomeKit::AuthenticationFailed, "Setup response 1: Invalid SRP peer" unless proof

          @stage = :await_proof
          Plist.dump({ "pk" => @srp.public_key, "proof" => proof })
        end

        def verify_proof(response)
          proof = response["proof"]
          unless data?(proof) && @srp.verify(proof)
            raise HomeKit::AuthenticationFailed, "Setup response 2: Server authentication failed"
          end
          key, iv = Fruit.setup_key_and_iv(@srp.shared_secret)
          encrypted, tag = Fruit.encrypt_gcm(key, iv, @identity.public_key)
          @stage = :await_identity
          Plist.dump({ "epk" => encrypted, "authTag" => tag })
        end

        def finish(response)
          unless data?(response["epk"]) && response["epk"].bytesize == 32 && data?(response["authTag"]) && response["authTag"].bytesize == 16
            raise HomeKit::InvalidRequest, "Setup response 3: Missing or invalid epk/authTag"
          end
          # As in the reference Fruit client, server authentication is the SRP
          # proof; the final encrypted key is not saved as a peer credential.
          @credentials = Credentials.new("".b.freeze, @identity, nil, nil)
          @stage = :complete
          nil
        end

        def data?(value) = value.is_a?(String) && value.encoding == Encoding::BINARY
      end

      class VerifyClient
        attr_reader :shared_secret

        def initialize(credentials:, device_id: nil, ephemeral: nil)
          raise ArgumentError, "Fruit device ID requires 16 bytes" if device_id && device_id.bytesize != 16

          @credentials = credentials
          @provided_ephemeral = ephemeral
        end

        def start
          @ephemeral = @provided_ephemeral || Crypto::X25519Key.generate
          @candidate_secret = @shared_secret = nil
          @stage = :await_peer
          "\x01\0\0\0".b + @ephemeral.public_key + @credentials.identity.public_key
        end

        def advance(bytes)
          case @stage
          when :await_peer
            raise HomeKit::InvalidRequest, "Verify response 1: Unexpected response (too short)" if bytes.bytesize < 96

            peer = bytes.byteslice(0, 32)
            peer_signature = bytes.byteslice(32, 64)
            @candidate_secret = @ephemeral.shared_secret(peer)
            raise HomeKit::AuthenticationFailed, "Verify request 2: Invalid peer public key" unless @candidate_secret

            signature = @credentials.identity.sign(@ephemeral.public_key + peer)
            key, iv = Fruit.key_and_iv(@candidate_secret, "Verify")
            # Continue the CTR stream after the 64-byte server signature, as the
            # Fruit wire exchange does when computing the client's response.
            encrypted = Fruit.ctr_transform(key, iv, peer_signature + signature).byteslice(64, 64)
            @stage = :await_finish
            "\0".b * 4 + encrypted
          when :await_finish
            @shared_secret = @candidate_secret.freeze
            @stage = :complete
            nil
          else raise HomeKit::InvalidRequest, "Unexpected Fruit verify response"
          end
        end
      end
    end
  end
end
