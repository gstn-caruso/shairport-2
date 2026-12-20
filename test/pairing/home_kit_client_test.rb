require "minitest/autorun"
require "shairport2/pairing/setup_client"
require "shairport2/pairing/verify_client"
require "shairport2/pairing/pairing_session"
require "shairport2/pairing/directory"

class HomeKitClientTest < Minitest::Test
  Pairing = Shairport2::Pairing
  DEVICE_ID = "00:11:22:33:44:55"

  def exchange(client, server)
    request = client.start
    while request
      request = client.advance(server.exchange(request))
    end
  end

  def test_normal_setup_and_verified_known_peer_produce_matching_ephemeral_keys
    directory = Pairing::Directory.new
    server = Pairing::SetupServer.new(device_id: DEVICE_ID, password: "1234", on_pair: directory.method(:upsert))
    client = Pairing::SetupClient.new(device_id: "controller", password: "1234")
    exchange(client, server)
    credentials = client.result.credentials
    assert_equal DEVICE_ID, credentials.server_identifier
    assert_equal client.result.credentials.identity.public_key, directory.lookup("controller")
    assert_equal server.result.peer_public_key, credentials.identity.public_key
    restored = Pairing::Credentials.import(credentials.export, device_id: "controller")
    assert_equal credentials.export, restored.export
    verifier = Pairing::VerifyClient.new(credentials: restored)
    accessory = Pairing::VerifyServer.new(device_id: DEVICE_ID, directory: directory)
    exchange(verifier, accessory)
    assert_equal accessory.shared_secret, verifier.shared_secret
    assert_equal 32, verifier.shared_secret.bytesize
  end

  def test_verified_directory_rejects_an_unknown_controller_and_correct_identity_with_wrong_key
    directory = Pairing::Directory.new
    identity = Pairing::Crypto::Ed25519Key.generate
    credentials = Pairing::Credentials.new("unknown", identity, DEVICE_ID,
      Pairing::Crypto::Ed25519Key.for_device_id(DEVICE_ID).public_key)
    [nil, Pairing::Crypto::Ed25519Key.generate.public_key].each do |key|
      directory.upsert("unknown", key) if key
      client = Pairing::VerifyClient.new(credentials: credentials)
      server = Pairing::VerifyServer.new(device_id: DEVICE_ID, directory: directory)
      response = server.exchange(client.start)
      failure = Pairing::Tlv.parse(server.exchange(client.advance(response)))
      assert_equal 4, failure.byte(:state)
      assert_equal 2, failure.byte(:error)
      assert_nil server.shared_secret
      assert_nil client.shared_secret
    end
  end

  def test_client_rejects_accessory_with_a_wrong_known_identity_key
    credentials = Pairing::Credentials.new("controller", Pairing::Crypto::Ed25519Key.generate, DEVICE_ID,
      Pairing::Crypto::Ed25519Key.generate.public_key)
    client = Pairing::VerifyClient.new(credentials: credentials)
    server = Pairing::VerifyServer.new(device_id: DEVICE_ID)
    assert_raises(Pairing::HomeKit::AuthenticationFailed) { client.advance(server.exchange(client.start)) }
    assert_nil client.shared_secret
  end

  def test_credentials_import_rejects_malformed_or_inconsistent_key_bytes
    assert_raises(ArgumentError) { Pairing::Credentials.import("not hex", device_id: "client") }
    assert_raises(ArgumentError) { Pairing::Credentials.import("00" * 64, device_id: "client") }
    key = Pairing::Crypto::Ed25519Key.generate
    restored = Pairing::Credentials.import(key.export_private_key.unpack1("H*"), device_id: "client")
    assert_equal key.public_key, restored.identity.public_key
    assert_nil restored.server_public_key
  end
end
