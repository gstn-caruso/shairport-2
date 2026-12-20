require "minitest/autorun"
require "shairport2/pairing/fruit_client"

class FruitClientTest < Minitest::Test
  Pairing = Shairport2::Pairing
  Fruit = Pairing::Fruit
  Plist = Shairport2::Protocol::AP2::PropertyList

  def test_fruit_setup_uses_binary_plists_srp_2048_sha1_and_encrypted_identity
    client = Fruit::SetupClient.new(password: "1234")
    first = client.start
    assert first.start_with?("bplist00")
    assert_equal({ "method" => "pin", "user" => "12:34:56:78:90:AB" }, Plist.load(first))
    peer = Pairing::Srp::Server.new(password: "1234", group: Pairing::Srp::FRUIT)
    proof = Plist.load(client.advance(Plist.dump({ "pk" => peer.public_key, "salt" => peer.salt })))
    assert_operator proof.fetch("pk").bytesize, :<=, 256
    assert_equal 20, proof.fetch("proof").bytesize
    response = peer.verify(proof.fetch("pk"), proof.fetch("proof"))
    assert_equal 40, peer.shared_secret.bytesize
    identity = Plist.load(client.advance(Plist.dump({ "proof" => response })))
    key, iv = Fruit.setup_key_and_iv(peer.shared_secret)
    public_key = Fruit.decrypt_gcm(key, iv, identity.fetch("epk"), identity.fetch("authTag"))
    assert_equal 32, public_key.bytesize
    assert_nil client.advance(Plist.dump({ "epk" => "e".b * 32, "authTag" => "t".b * 16 }))
    assert_equal public_key, client.credentials.identity.public_key
    assert_equal 128, client.credentials.export.bytesize
  end

  def test_verify_uses_fresh_ephemeral_and_produces_actual_secret_and_signature
    credentials = Pairing::Credentials.new("controller", Pairing::Crypto::Ed25519Key.generate, nil, nil)
    verifier = Fruit::VerifyClient.new(credentials: credentials)
    request = verifier.start
    second = verifier.start
    refute_equal request.byteslice(4, 32), second.byteslice(4, 32)
    assert_equal "\x01\0\0\0".b, second.byteslice(0, 4)
    server = Pairing::Crypto::X25519Key.generate
    secret = server.shared_secret(second.byteslice(4, 32))
    response = verifier.advance(server.public_key + "s" * 64)
    assert_equal "\0".b * 4, response.byteslice(0, 4)
    key, iv = Fruit.key_and_iv(secret, "Verify")
    signature = Fruit.ctr_transform(key, iv, "\0" * 64 + response.byteslice(4..)).byteslice(64, 64)
    assert Pairing::Crypto::Ed25519Key.verify(public_key: credentials.identity.public_key, signature: signature,
      message: second.byteslice(4, 32) + server.public_key)
    assert_nil verifier.shared_secret
    assert_nil verifier.advance("")
    assert_equal secret, verifier.shared_secret
    refute_equal "\0" * 32, verifier.shared_secret
  end

  def test_malformed_setup_and_invalid_peer_are_rejected
    setup = Fruit::SetupClient.new(password: "1234")
    setup.start
    assert_raises(Pairing::HomeKit::InvalidRequest) { setup.advance("bplist00") }
    assert_raises(Pairing::HomeKit::InvalidRequest) { setup.advance(Plist.dump({ "pk" => "not binary", "salt" => "salt" })) }
    credentials = Pairing::Credentials.new("controller", Pairing::Crypto::Ed25519Key.generate, nil, nil)
    verifier = Fruit::VerifyClient.new(credentials: credentials)
    verifier.start
    assert_raises(Pairing::HomeKit::InvalidRequest) { verifier.advance("short") }
    assert_raises(Pairing::HomeKit::AuthenticationFailed) { verifier.advance("\0" * 96) }
    assert_nil verifier.shared_secret
  end
end
