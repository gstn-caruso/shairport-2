require "minitest/autorun"
require "shairport2"
require "shairport2/protocol/rtsp/information"

class RtspInformationTest < Minitest::Test
  RTSP = Shairport2::Protocol::RTSP
  Settings = Data.define(:network, :channels)
  Network = Data.define(:service_name, :model, :srcvers, :osvers, :firmware_version, :airplay_device_id, :ap1_prefix, :password)
  Channels = Data.define(:six_channel_layout_mask, :eight_channel_layout_mask)
  Session = Data.define(:peer_address, :peer_port, :group_id, :group_contains_leader, :suggested_volume)
  Principal = Data.define(:status_flags, :feedback)

  def setup
    @network = Network.new("Cocina".b, "ShairportSync", "366.0", "15.0", "7.1.0", "12:34:56:78:9a:bc", [0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc], nil)
    @identity = Shairport2::DeviceIdentity.from(@network, random_uuid: -> { "pgid" })
    @flags = 4
    @public_key = (0..31).to_a.pack("C*")
    @state = Object.new
    @state.define_singleton_method(:status_flags) { 4 | (@enabled ? 1024 : 0) }
    @state.define_singleton_method(:home_access=) { |enabled| @enabled = enabled }
    @state.define_singleton_method(:feedback) { nil }
    settings = Settings.new(@network, Channels.new(1, 0))
    @information = RTSP::Information.new(settings: settings, identity: @identity, public_key: @public_key, state: @state)
    @session = Session.new("192.0.2.1", 55000, "group", true, Shairport2::Volume::AirPlayVolume.new(-24))
  end

  def test_info_response_contains_reference_fields_and_binary_txt_records
    info = @information.info(@session)
    assert_equal 2, info.fetch("vv")
    assert_equal false, info.fetch("playbackCapabilities").fetch("supportsInterstitials")
    assert_equal "Cocina", info.fetch("name")
    assert_equal Encoding::UTF_8, info.fetch("name").encoding
    assert_equal "192.0.2.1:55000", info.fetch("senderAddress")
    assert_equal(-24.0, info.fetch("initialVolume"))
    assert_equal @public_key, info.fetch("pk")
    assert_equal @identity.pi, info.fetch("pi")
    assert_equal @identity.psi, info.fetch("psi")
    assert_equal @identity.features, info.fetch("features")
    assert_equal @identity.fex, info.fetch("featuresEx")
    assert_equal 4, info.fetch("statusFlags")
    assert_equal({"audioStream" => 21235712, "bufferStream" => 0x8000e40000}, info.fetch("supportedFormats"))
    records = unpack_records(info.fetch("txtAirPlay"))
    assert_equal ["acl=0", "btaddr=00:00:00:00:00:00", "deviceid=12:34:56:78:9a:bc", "fex=#{@identity.fex}",
                  "features=0x405C4A00,0x18340", "flags=0x4", "gid=group", "igl=0", "gcgl=1", "pgid=pgid",
                  "model=ShairportSync", "protovers=1.1", "pi=#{@identity.pi}", "psi=#{@identity.psi}",
                  "pk=#{@public_key.unpack1('H*')}", "srcvers=366.0", "osvers=15.0", "vv=2"], records
    roundtrip = Shairport2::Protocol::AP2::PropertyList.load(Shairport2::Protocol::AP2::PropertyList.dump(info))
    assert_equal info, roundtrip
  end

  def test_info_and_dns_txt_entries_preserve_native_fixed_buffer_limits
    group_id = "x" * 400
    info = @information.info(@session.with(group_id: group_id))
    record = unpack_records(info.fetch("txtAirPlay")).find { |entry| entry.start_with?("gid=") }
    assert_equal "gid=" + "x" * 251, record
    records = Shairport2::Discovery::TxtRecords.new(network: @network, identity: @identity, public_key: @public_key)
    record = records.airplay(status_flags: 4, group_id: group_id).find { |entry| entry.start_with?("gid=") }
    assert_equal "gid=" + "x" * 123, record
    nul_group = unpack_records(@information.info(@session.with(group_id: "valid\0ignored")).fetch("txtAirPlay"))
    assert_includes nul_group, "gid=valid"
  end

  def test_configure_updates_bit_and_returns_public_identity
    response = @information.configure({"ConfigurationDictionary" => {"Enable_HK_Access_Control" => true}})
    assert_equal({"Identifier" => @identity.pi, "Enable_HK_Access_Control" => true, "PublicKey" => @public_key,
                  "Device_Name" => "Cocina", "Access_Control_Level" => 0}, response)
    assert_equal 1028, @information.info(@session).fetch("statusFlags")
    assert_empty @information.configure({})
    assert_equal 1028, @information.info(@session).fetch("statusFlags")
    assert_empty @information.configure({"ConfigurationDictionary" => {"Enable_HK_Access_Control" => false}})
    assert_equal 4, @information.info(@session).fetch("statusFlags")
  end

  private

  def unpack_records(bytes)
    result = []
    offset = 0
    while offset < bytes.bytesize
      length = bytes.getbyte(offset)
      result << bytes.byteslice(offset + 1, length)
      offset += length + 1
    end
    result
  end
end
