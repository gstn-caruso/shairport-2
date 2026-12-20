require "minitest/autorun"
require "shairport2/pairing/srp"

class PairingSrpTest < Minitest::Test
  Srp = Shairport2::Pairing::Srp

  def test_srp_3072_sha512_authenticates_and_agrees_on_shared_secret
    server = Srp::Server.new(password: "1234", salt: "\0" + "s" * 15, private_ephemeral: "b" * 32)
    client = Srp::Client.new(password: "1234", private_ephemeral: "a" * 32)
    assert_equal 15, server.salt.bytesize
    assert_operator server.public_key.bytesize, :<=, 384
    assert_operator client.public_key.bytesize, :<=, 384
    proof = client.challenge(server.salt, server.public_key)
    assert_equal 64, proof.bytesize
    refute client.shared_secret
    refute server.shared_secret
    server_proof = server.verify(client.public_key, proof)
    assert_equal 64, server_proof.bytesize
    assert client.verify(server_proof)
    assert_equal server.shared_secret, client.shared_secret
    assert_equal 64, client.shared_secret.bytesize
  end

  def test_wrong_password_and_altered_proof_never_expose_shared_key
    server = Srp::Server.new(password: "1234")
    incorrect = Srp::Client.new(password: "4321")
    proof = incorrect.challenge(server.salt, server.public_key)
    assert_nil server.verify(incorrect.public_key, proof)
    assert_nil server.shared_secret
    refute incorrect.verify("\0" * 64)
    assert_nil incorrect.shared_secret

    correct = Srp::Client.new(password: "1234")
    proof = correct.challenge(server.salt, server.public_key)
    response = server.verify(correct.public_key, proof)
    refute correct.verify(response.byteslice(0, 63))
    assert_nil correct.shared_secret
    assert correct.verify(response)
  end

  def test_srp_rejects_zero_multiple_of_n_and_oversized_peer_values
    server = Srp::Server.new(password: "3939")
    client = Srp::Client.new(password: "3939")
    ["", "\0", Srp.bytes(Srp::N), "\xff" * 385].each do |bad_public|
      assert_nil server.verify(bad_public, "\0" * 64)
      assert_nil client.challenge(server.salt, bad_public)
    end
    assert_nil server.shared_secret
    assert_nil client.shared_secret
  end
end
