require "minitest/autorun"
require "shairport2"

class DeviceIdentityTest < Minitest::Test
  NetworkIdentity = Data.define(:airplay_device_id, :ap1_prefix, :password)

  def test_runtime_identity_matches_reference_uuids_features_and_password_status
    network = NetworkIdentity.new("00:01:02:03:04:05", [0, 1, 2, 3, 4, 5], "password")
    identity = Shairport2::DeviceIdentity.from(network, random_uuid: -> { "test-group" })

    assert_equal "00:01:02:03:04:05", identity.device_id
    assert_equal "cb71a51c-ff09-5f18-a25a-aec24ec0698c", identity.pi
    assert_equal "d15ae539-3188-4fd7-b724-dd7888b4b4ed", identity.psi
    assert_equal "test-group", identity.pgid
    assert_equal 0x00018340405c4a00, identity.features
    assert_equal "AEpcQECDAQA", identity.fex
    assert_equal 0x84, identity.status_flags
  end

  def test_unprotected_receiver_has_audio_cable_status_only
    network = NetworkIdentity.new("00:01:02:03:04:05", [0, 1, 2, 3, 4, 5], nil)
    assert_equal 4, Shairport2::DeviceIdentity.from(network).status_flags
  end
end
