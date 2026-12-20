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

require "openssl"
require "securerandom"
require_relative "crypto"

module Shairport2
  module Pairing
    module Srp
      WIDTH = 384
      USERNAME = "Pair-Setup".b.freeze
      N = OpenSSL::BN.new(<<~HEX.delete("\n"), 16).freeze
        FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74
        020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437
        4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED
        EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05
        98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB
        9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B
        E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718
        3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33
        A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7
        ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864
        D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E2
        08E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF
      HEX
      G = OpenSSL::BN.new("5").freeze

      FRUIT_N = OpenSSL::BN.new(<<~HEX.delete("\n"), 16).freeze
        AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050
        A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9DA04FD50
        E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B8
        55F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA71D281E446B14773B
        CA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748
        544523B524B0D57D5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6
        AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB6
        94B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73
      HEX
      FRUIT_G = OpenSSL::BN.new("2").freeze

      def self.number(bytes) = OpenSSL::BN.new(bytes, 2)
      def self.bytes(number) = number.to_s(2)

      def self.private_number(value)
        if value
          secret = number(value)
          raise ArgumentError, "SRP private ephemeral must be nonzero" if secret.zero?

          return secret
        end

        loop do
          secret = number(SecureRandom.random_bytes(32))
          return secret unless secret.zero?
        end
      end

      def self.random_salt
        # The native HomeKit client requires a 16-byte salt; a leading zero is
        # dropped by the SRP big-number representation used in the exchange.
        loop do
          salt = SecureRandom.random_bytes(16)
          return salt unless salt.getbyte(0).zero?
        end
      end

      class Group
        attr_reader :modulus, :generator, :multiplier, :proof_size, :width

        def initialize(modulus:, generator:, username:, digest_name:, double_session_hash: false)
          @modulus = modulus
          @generator = generator
          @username = username.b.freeze
          @digest_name = digest_name
          @double_session_hash = double_session_hash
          @width = modulus.num_bytes
          @proof_size = OpenSSL::Digest.new(digest_name).digest_length
          @multiplier = padded_hash(modulus, generator).freeze
          @group_hash = digest(Srp.bytes(modulus)).bytes.zip(digest(Srp.bytes(generator)).bytes)
            .map { |left, right| left ^ right }.pack("C*").freeze
        end

        def digest(*parts) = OpenSSL::Digest.digest(@digest_name, parts.join)

        def padded_hash(left, right)
          Srp.number(digest(Srp.bytes(left).rjust(width, "\0"), Srp.bytes(right).rjust(width, "\0")))
        end

        def password_exponent(salt, password)
          Srp.number(digest(Srp.bytes(salt), digest(@username, ":", password.b)))
        end

        def power(base, exponent)
          secret = exponent.dup
          secret.set_flags(OpenSSL::BN::CONSTTIME)
          base.mod_exp(secret, modulus)
        end

        def peer_public(value)
          return if value.bytesize > width || value.empty?

          candidate = Srp.number(value)
          candidate unless (candidate % modulus).zero?
        end

        def derive_session_key(shared)
          bytes = Srp.bytes(shared)
          return digest(bytes) unless @double_session_hash

          digest(bytes, [0].pack("N")) + digest(bytes, [1].pack("N"))
        end

        def proofs(salt, client_public, server_public, shared_key)
          controller = digest(@group_hash, digest(@username), Srp.bytes(salt), Srp.bytes(client_public), Srp.bytes(server_public), shared_key)
          accessory = digest(Srp.bytes(client_public), controller, shared_key)
          [controller, accessory]
        end
      end

      HOMEKIT = Group.new(modulus: N, generator: G, username: USERNAME, digest_name: "SHA512").freeze
      FRUIT = Group.new(modulus: FRUIT_N, generator: FRUIT_G, username: "12:34:56:78:90:AB", digest_name: "SHA1", double_session_hash: true).freeze

      class Server
        attr_reader :salt, :public_key, :shared_secret

        def initialize(password:, salt: Srp.random_salt, private_ephemeral: nil, group: HOMEKIT)
          @group = group
          @salt_number = Srp.number(salt)
          @salt = Srp.bytes(@salt_number).freeze
          @private = Srp.private_number(private_ephemeral)
          exponent = group.password_exponent(@salt_number, password)
          @verifier = group.power(group.generator, exponent)
          @public = group.multiplier.mod_mul(@verifier, group.modulus).mod_add(group.power(group.generator, @private), group.modulus)
          @public_key = Srp.bytes(@public).freeze
          @shared_secret = nil
        end

        def verify(client_public_key, client_proof)
          @shared_secret = nil
          client_public = @group.peer_public(client_public_key)
          return unless client_public && client_proof.bytesize == @group.proof_size

          scrambling = @group.padded_hash(client_public, @public)
          return if scrambling.zero?

          base = client_public.mod_mul(@group.power(@verifier, scrambling), @group.modulus)
          shared = @group.power(base, @private)
          key = @group.derive_session_key(shared)
          expected, response = @group.proofs(@salt_number, client_public, @public, key)
          return unless Crypto.secure_compare(expected, client_proof)

          @shared_secret = key.freeze
          response
        end
      end

      class Client
        attr_reader :public_key, :shared_secret

        def initialize(password:, private_ephemeral: nil, group: HOMEKIT)
          @group = group
          @password = password.b.freeze
          @private = Srp.private_number(private_ephemeral)
          @public = group.power(group.generator, @private)
          @public_key = Srp.bytes(@public).freeze
          @shared_secret = nil
        end

        def challenge(salt, server_public_key)
          @shared_secret = @candidate_key = @expected = nil
          server_public = @group.peer_public(server_public_key)
          return unless server_public

          salt_number = Srp.number(salt)
          scrambling = @group.padded_hash(@public, server_public)
          return if scrambling.zero?

          exponent = @group.password_exponent(salt_number, @password)
          verifier = @group.power(@group.generator, exponent)
          base = server_public.mod_sub(@group.multiplier.mod_mul(verifier, @group.modulus), @group.modulus)
          return if base.zero?

          secret = @group.power(base, @private + scrambling * exponent)
          @candidate_key = @group.derive_session_key(secret)
          proof, @expected = @group.proofs(salt_number, @public, server_public, @candidate_key)
          proof
        end

        def verify(accessory_proof)
          @shared_secret = nil
          return false unless @expected && Crypto.secure_compare(@expected, accessory_proof)

          @shared_secret = @candidate_key.freeze
          true
        end
      end
    end
  end
end
