require "minitest/autorun"
require "ffi"
require "shairport2/pairing/crypto"

class PairingCryptoTest < Minitest::Test
  Crypto = Shairport2::Pairing::Crypto

  module ReferenceSodium
    extend FFI::Library
    ffi_lib ["libsodium.so.26", "libsodium.so.23", "libsodium.so"]
    attach_function :sodium_init, [], :int
    attach_function :crypto_sign_seed_keypair, [:pointer, :pointer, :pointer], :int
    attach_function :crypto_sign_detached, [:pointer, :pointer, :pointer, :ulong_long, :pointer], :int
    attach_function :crypto_scalarmult_curve25519_base, [:pointer, :pointer], :int
    attach_function :crypto_scalarmult_curve25519, [:pointer, :pointer, :pointer], :int
    attach_function :crypto_aead_chacha20poly1305_ietf_encrypt, [:pointer, :pointer, :pointer, :ulong_long,
      :pointer, :ulong_long, :pointer, :pointer, :pointer], :int
  end

  def setup
    assert_operator ReferenceSodium.sodium_init, :>=, 0
  end

  def buffer(bytes)
    FFI::MemoryPointer.from_string(bytes)
  end

  def test_chacha20_poly1305_authenticates_ciphertext_and_additional_data
    key = (0...32).to_a.pack("C*")
    nonce = (0...12).to_a.pack("C*")
    plaintext = "\0AirPlay\xff".b
    aad = "\x08\0".b
    encrypted = Crypto.chacha20_poly1305_encrypt(key: key, nonce: nonce, aad: aad, plaintext: plaintext)
    assert_equal plaintext.bytesize + 16, encrypted.bytesize
    assert_equal plaintext, Crypto.chacha20_poly1305_decrypt(key: key, nonce: nonce, aad: aad, encrypted: encrypted)
    tampered = encrypted.dup
    tampered.setbyte(-1, tampered.getbyte(-1) ^ 1)
    assert_nil Crypto.chacha20_poly1305_decrypt(key: key, nonce: nonce, aad: aad, encrypted: tampered)
    assert_nil Crypto.chacha20_poly1305_decrypt(key: key, nonce: nonce, aad: "bad", encrypted: encrypted)
    assert_nil Crypto.chacha20_poly1305_decrypt(key: key, nonce: nonce, aad: aad, encrypted: "short")

    native = FFI::MemoryPointer.new(:uint8, encrypted.bytesize)
    length = FFI::MemoryPointer.new(:ulong_long)
    result = ReferenceSodium.crypto_aead_chacha20poly1305_ietf_encrypt(native, length, buffer(plaintext), plaintext.bytesize,
      buffer(aad), aad.bytesize, nil, buffer(nonce), buffer(key))
    assert_equal 0, result
    assert_equal encrypted, native.read_bytes(length.read_ulong_long)
  end

  def test_empty_plaintext_has_a_full_authenticated_tag_and_sizes_are_checked
    key = "k" * 32
    nonce = "n" * 12
    encrypted = Crypto.chacha20_poly1305_encrypt(key: key, nonce: nonce, plaintext: "")
    assert_equal 16, encrypted.bytesize
    assert_equal "", Crypto.chacha20_poly1305_decrypt(key: key, nonce: nonce, encrypted: encrypted)
    assert_raises(ArgumentError) { Crypto.chacha20_poly1305_encrypt(key: "k", nonce: nonce, plaintext: "") }
    assert_raises(ArgumentError) { Crypto.chacha20_poly1305_decrypt(key: key, nonce: "n", encrypted: encrypted) }
  end

  def test_ed25519_key_and_signature_match_reference_sodium_seed_keypair
    seed = (0...32).to_a.pack("C*")
    message = "\x00pairing\xff".b
    key = Crypto::Ed25519Key.from_seed(seed)
    public_key = FFI::MemoryPointer.new(:uint8, 32)
    secret_key = FFI::MemoryPointer.new(:uint8, 64)
    assert_equal 0, ReferenceSodium.crypto_sign_seed_keypair(public_key, secret_key, buffer(seed))
    assert_equal key.public_key, public_key.read_bytes(32)
    signature = FFI::MemoryPointer.new(:uint8, 64)
    assert_equal 0, ReferenceSodium.crypto_sign_detached(signature, nil, buffer(message), message.bytesize, secret_key)
    assert_equal key.sign(message), signature.read_bytes(64)
    assert Crypto::Ed25519Key.verify(public_key: key.public_key, signature: key.sign(message), message: message)
    refute Crypto::Ed25519Key.verify(public_key: key.public_key, signature: key.sign(message), message: "altered")
    refute Crypto::Ed25519Key.verify(public_key: key.public_key, signature: "short", message: message)
    assert_equal key.public_key, Crypto::Ed25519Key.for_device_id(seed + "ignored").public_key
    refute_equal Crypto::Ed25519Key.generate.public_key, Crypto::Ed25519Key.generate.public_key
  end

  def test_x25519_matches_reference_sodium_and_rejects_invalid_or_low_order_peers
    alice_secret = (0...32).to_a.pack("C*")
    bob_secret = (32...64).to_a.pack("C*")
    alice = Crypto::X25519Key.from_private_key(alice_secret)
    bob = Crypto::X25519Key.from_private_key(bob_secret)
    native_public = FFI::MemoryPointer.new(:uint8, 32)
    assert_equal 0, ReferenceSodium.crypto_scalarmult_curve25519_base(native_public, buffer(alice_secret))
    assert_equal alice.public_key, native_public.read_bytes(32)
    native_secret = FFI::MemoryPointer.new(:uint8, 32)
    assert_equal 0, ReferenceSodium.crypto_scalarmult_curve25519(native_secret, buffer(alice_secret), buffer(bob.public_key))
    assert_equal native_secret.read_bytes(32), alice.shared_secret(bob.public_key)
    assert_equal alice.shared_secret(bob.public_key), bob.shared_secret(alice.public_key)
    assert_nil alice.shared_secret("\0" * 32)
    assert_nil alice.shared_secret("short")
    refute_equal Crypto::X25519Key.generate.public_key, Crypto::X25519Key.generate.public_key
  end

  def test_hkdf_sha512_matches_extract_expand_used_by_native_pairing
    secret = "\0secret\xff".b
    salt = "Control-Salt"
    info = "Control-Read-Encryption-Key"
    extract = OpenSSL::HMAC.digest("SHA512", salt, secret)
    expand = OpenSSL::HMAC.digest("SHA512", extract, info + "\x01")
    assert_equal expand.byteslice(0, 32), Crypto.hkdf_sha512(secret: secret, salt: salt, info: info)
  end
end
