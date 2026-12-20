require "openssl"

module Shairport2
  module Pairing
    module Crypto
      KEY_SIZE = 32
      NONCE_SIZE = 12
      TAG_SIZE = 16
      SIGNATURE_SIZE = 64

      def self.chacha20_poly1305_encrypt(key:, nonce:, plaintext:, aad: "".b)
        validate_size(key, KEY_SIZE, "key")
        validate_size(nonce, NONCE_SIZE, "nonce")
        cipher = OpenSSL::Cipher.new("chacha20-poly1305")
        cipher.encrypt
        cipher.key = key
        cipher.iv = nonce
        cipher.auth_data = aad
        encrypted = plaintext.empty? ? "".b : cipher.update(plaintext)
        encrypted + cipher.final + cipher.auth_tag(TAG_SIZE)
      end

      # The provider returns decrypted bytes only after authenticating the whole tag.
      def self.chacha20_poly1305_decrypt(key:, nonce:, encrypted:, aad: "".b)
        validate_size(key, KEY_SIZE, "key")
        validate_size(nonce, NONCE_SIZE, "nonce")
        return if encrypted.bytesize < TAG_SIZE

        ciphertext = encrypted.byteslice(0, encrypted.bytesize - TAG_SIZE)
        tag = encrypted.byteslice(-TAG_SIZE, TAG_SIZE)
        cipher = OpenSSL::Cipher.new("chacha20-poly1305")
        cipher.decrypt
        cipher.key = key
        cipher.iv = nonce
        cipher.auth_tag = tag
        cipher.auth_data = aad
        plaintext = ciphertext.empty? ? "".b : cipher.update(ciphertext)
        plaintext + cipher.final
      rescue OpenSSL::Cipher::CipherError
        nil
      end

      def self.hkdf_sha512(secret:, salt:, info:, length: KEY_SIZE)
        OpenSSL::KDF.hkdf(secret, salt: salt, info: info, length: length, hash: "SHA512")
      end

      def self.secure_compare(left, right)
        left.bytesize == right.bytesize && OpenSSL.fixed_length_secure_compare(left, right)
      end

      def self.validate_size(value, size, name)
        raise ArgumentError, "#{name} requires #{size} bytes" unless value.bytesize == size
      end

      class Ed25519Key
        def self.generate
          new(OpenSSL::PKey.generate_key("ED25519"))
        end

        def self.from_seed(seed)
          Crypto.validate_size(seed, KEY_SIZE, "Ed25519 seed")
          new(OpenSSL::PKey.new_raw_private_key("ED25519", seed))
        end

        def self.for_device_id(device_id)
          from_seed(device_id.b.byteslice(0, KEY_SIZE).ljust(KEY_SIZE, "\0"))
        end

        def self.from_exported_key(bytes)
          Crypto.validate_size(bytes, KEY_SIZE * 2, "Ed25519 exported private key")
          key = from_seed(bytes.byteslice(0, KEY_SIZE))
          unless Crypto.secure_compare(key.public_key, bytes.byteslice(KEY_SIZE, KEY_SIZE))
            raise ArgumentError, "Ed25519 exported public key does not match its seed"
          end
          key
        end

        def self.verify(public_key:, signature:, message:)
          return false if public_key.bytesize != KEY_SIZE || signature.bytesize != SIGNATURE_SIZE

          OpenSSL::PKey.new_raw_public_key("ED25519", public_key).verify(nil, signature, message)
        rescue OpenSSL::PKey::PKeyError
          false
        end

        def initialize(key)
          @key = key
        end
        private_class_method :new

        def public_key = @key.raw_public_key
        def sign(message) = @key.sign(nil, message)

        def export_private_key = @key.raw_private_key + public_key
      end

      class X25519Key
        def self.generate
          new(OpenSSL::PKey.generate_key("X25519"))
        end

        def self.from_private_key(key)
          Crypto.validate_size(key, KEY_SIZE, "X25519 private key")
          new(OpenSSL::PKey.new_raw_private_key("X25519", key))
        end

        def initialize(key)
          @key = key
        end
        private_class_method :new

        def public_key = @key.raw_public_key

        def shared_secret(peer_public_key)
          return if peer_public_key.bytesize != KEY_SIZE

          @key.derive(OpenSSL::PKey.new_raw_public_key("X25519", peer_public_key))
        rescue OpenSSL::PKey::PKeyError
          nil
        end
      end
    end
  end
end
