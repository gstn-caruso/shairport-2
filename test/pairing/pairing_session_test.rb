require "minitest/autorun"
require "shairport2/pairing/pairing_session"
require "shairport2/pairing/setup_client"
require "shairport2/pairing/verify_client"

class PairingSessionTest < Minitest::Test
  Pairing = Shairport2::Pairing
  Tlv = Pairing::Tlv
  DEVICE_ID = "00:11:22:33:44:55"

  def test_transient_setup_authenticates_and_prepares_control_event_and_data_ciphers
    session = Pairing::PairingSession.new(device_id: DEVICE_ID)
    client = Pairing::Srp::Client.new(password: "3939")
    first = session.setup(Tlv.new.add_byte(:state, 1).add_byte(:method, 0).add_byte(:flags, 0x10).encode)
    assert_equal 200, first.status
    challenge = Tlv.parse(first.body)
    assert_equal 2, challenge.byte(:state)
    proof = client.challenge(challenge[:salt], challenge[:public_key])
    second = session.setup(Tlv.new.add_byte(:state, 3).add(:public_key, client.public_key).add(:proof, proof).encode)
    assert_equal 200, second.status
    response = Tlv.parse(second.body)
    assert_equal 4, response.byte(:state)
    assert client.verify(response[:proof])
    assert session.control_cipher
    assert session.event_cipher
    [:control, :event].zip([session.control_cipher, session.event_cipher]).each do |name, cipher|
      peer = Pairing::ChannelCipher.new(secret: client.shared_secret, channel: name, role: :client)
      assert_equal "hello\0", peer.decrypt_available(cipher.encrypt("hello\0")).plaintext
    end
    data = session.prepare_data_cipher(18446744073709551615)
    peer = Pairing::ChannelCipher.new(secret: client.shared_secret, channel: :data, role: :client, salt_suffix: "18446744073709551615")
    assert_equal "data", peer.decrypt_available(data.encrypt("data")).plaintext
    session.release
    assert_nil session.control_cipher
    assert_nil session.event_cipher
    assert_nil session.data_cipher
    assert_nil session.prepare_data_cipher(1)
  end

  def test_normal_setup_and_legitimate_verification_keep_receiver_channels_inactive
    session = Pairing::PairingSession.new(device_id: DEVICE_ID, password: "1234")
    client = Pairing::SetupClient.new(device_id: "controller", password: "1234")
    request = client.start
    while request
      reply = session.setup(request)
      assert_equal 200, reply.status
      request = client.advance(reply.body)
    end
    assert_nil session.control_cipher
    assert_nil session.event_cipher
    verifier = Pairing::VerifyClient.new(credentials: client.result.credentials)
    request = verifier.start
    while request
      reply = session.verify(request)
      assert_equal 200, reply.status
      request = verifier.advance(reply.body)
    end
    assert_equal 32, verifier.shared_secret.bytesize
    assert_nil session.control_cipher
    assert_nil session.event_cipher
    assert_nil session.prepare_data_cipher(42)
  end

  def test_wrong_pin_returns_authentication_tlv_without_activating_encryption
    session = Pairing::PairingSession.new(device_id: DEVICE_ID, password: "1234")
    client = Pairing::SetupClient.new(device_id: "controller", password: "4321")
    challenge = session.setup(client.start)
    failure = session.setup(client.advance(challenge.body))
    assert_equal 200, failure.status
    message = Tlv.parse(failure.body)
    assert_equal 4, message.byte(:state)
    assert_equal 2, message.byte(:error)
    assert_nil session.control_cipher
    assert_raises(Pairing::HomeKit::InvalidRequest) { client.advance(failure.body) }
  end

  def test_malformed_states_and_low_order_peer_do_not_create_cipher_or_crash
    session = Pairing::PairingSession.new(device_id: DEVICE_ID)
    2.times do
      bad = [6, 1, 255].pack("C*")
      assert_equal 470, session.setup(bad).status
      assert_equal 470, session.verify(bad).status
    end
    out_of_order = Tlv.new.add_byte(:state, 3).add(:public_key, "x").add(:proof, "\0" * 64).encode
    assert_equal 470, session.setup(out_of_order).status
    low_order = Tlv.new.add_byte(:state, 1).add(:public_key, "\0" * 32).encode
    assert_equal 470, session.verify(low_order).status
    assert_nil session.control_cipher
    client = Pairing::SetupClient.new(device_id: "client", transient: true)
    challenge = session.setup(client.start)
    final = session.setup(client.advance(challenge.body))
    assert_equal 200, final.status
    assert_nil client.advance(final.body)
    assert session.control_cipher
  end

  def test_bad_identity_tag_returns_470_and_no_new_channels
    session = Pairing::PairingSession.new(device_id: DEVICE_ID, password: "1234")
    client = Pairing::SetupClient.new(device_id: "client", password: "1234")
    challenge = session.setup(client.start)
    proof = session.setup(client.advance(challenge.body))
    identity = client.advance(proof.body).dup
    identity.setbyte(-1, identity.getbyte(-1) ^ 1)
    result = session.setup(identity)
    assert_equal 470, result.status
    assert_nil result.body
    assert_nil session.control_cipher
  end
end
