require "minitest/autorun"
require "tmpdir"
require "shairport2"

class NetworkSettingsTest < Minitest::Test
  def test_default_identity_and_service_settings_come_from_the_environment
    settings = load("").network

    assert_equal "Receiver", settings.service_name
    assert_equal "00:01:02:03:04:05", settings.airplay_device_id
    assert_equal [0, 1, 2, 3, 4, 5], settings.ap1_prefix
    assert_equal [0, 1, 2, 3, 4, 5], settings.hw_addr
    assert_equal "shairport-2", settings.app_name
    assert_equal "_raop._tcp", settings.regtype
    assert_equal "_airplay._tcp", settings.regtype2
    assert_equal "ShairportSync", settings.model
    assert_equal "366.0", settings.srcvers
    assert_equal "15.0", settings.osvers
    assert_equal "test-firmware", settings.firmware_version
    assert_equal :big, settings.endianness
    assert_equal "/test-nqptp", settings.nqptp_shared_memory_interface_name
    assert_nil settings.password
    assert_nil settings.interface
    assert_equal 0, settings.interface_index
    assert_equal 2.0, settings.missing_port_dacp_scan_interval_seconds
  end

  def test_configured_service_name_password_and_registration_type_are_preserved
    settings = load(<<~CONF).network
      general = {
        name = "%h %v %V";
        password = "test credential";
        regtype = "_custom._tcp";
      };
    CONF

    assert_equal "receiver 1.2.3 1.2.3-test", settings.service_name
    assert_equal "test credential", settings.password
    assert_equal "_custom._tcp", settings.regtype
    assert_equal "_airplay._tcp", settings.regtype2
  end

  def test_device_identifier_replaces_the_mac_and_adds_the_configured_offset
    settings = load('general = { airplay_device_id = 0x112233445566L; airplay_device_id_offset = 1L; };').network

    assert_equal "11:22:33:44:55:67", settings.airplay_device_id
    assert_equal [0x11, 0x22, 0x33, 0x44, 0x55, 0x67], settings.ap1_prefix
    assert_equal [0, 1, 2, 3, 4, 5], settings.hw_addr
    assert_equal "00:01:02:03:04:07", load('general = { airplay_device_id_offset = 2; };').network.airplay_device_id
  end

  def test_device_identifier_retains_the_low_48_bits_after_signed_conversion_and_addition
    assert_equal "00:00:00:00:00:00", load('general = { airplay_device_id = -1L; airplay_device_id_offset = 1; };').network.airplay_device_id
    assert_equal "ff:ff:ff:ff:ff:ff", load('general = { airplay_device_id = 0; airplay_device_id_offset = -1L; };').network.airplay_device_id
    assert_equal "00:00:00:00:00:00", load('general = { airplay_device_id = 0xffffffffffffL; airplay_device_id_offset = 1L; };').network.airplay_device_id
    assert_equal "00:00:00:00:00:01", load('general = { airplay_device_id = 1.9; airplay_device_id_offset = -0.9; };').network.airplay_device_id
  end

  def test_named_interface_uses_environment_index_or_records_a_notice_when_missing
    active = load('general = { interface = "test0"; };')
    assert_equal "test0", active.network.interface
    assert_equal 7, active.network.interface_index
    assert_empty active.diagnostics_log

    absent = load('general = { interface = "missing"; };')
    assert_nil absent.network.interface
    assert_equal 0, absent.network.interface_index
    assert_equal [[:notice, 'The mdns service interface "missing" was not found, so the setting has been ignored.']],
                 absent.diagnostics_log.map { |entry| [entry.kind, entry.message] }
  end

  def test_dacp_scan_interval_accepts_inclusive_limits_and_warns_for_invalid_values
    [0, 1.25, 300].each do |value|
      settings = load("general = { missing_port_dacp_scan_interval_seconds = #{value}; };")
      assert_equal value.to_f, settings.network.missing_port_dacp_scan_interval_seconds
      assert_empty settings.diagnostics_log
    end

    [-0.01, 300.01].each do |value|
      settings = load("general = { missing_port_dacp_scan_interval_seconds = #{value}; };")
      assert_equal 2.0, settings.network.missing_port_dacp_scan_interval_seconds
      assert_equal [:warning], settings.diagnostics_log.map(&:kind)
      assert_equal format('Invalid general missing_port_dacp_scan_interval_seconds setting "%f". ' \
                          'It should be between 0.0 and 300.0, inclusive. The setting remains at 2.000000 seconds.', value),
                   settings.diagnostics_log.first.message
    end
  end

  def test_empty_values_are_ignored_and_network_warnings_follow_reference_order
    settings = load(<<~CONF)
      general = {
        name = "";
        password = "";
        interface = "";
        regtype = "";
        missing_port_dacp_scan_interval_seconds = -1;
      };
    CONF

    assert_equal "Receiver", settings.network.service_name
    assert_nil settings.network.password
    assert_nil settings.network.interface
    assert_equal "_raop._tcp", settings.network.regtype
    assert_equal [:warning, :warning, :notice, :warning, :warning], settings.diagnostics_log.map(&:kind)
    assert_equal [
      'The "general.name" parameter is an empty string and has been ignored.',
      'The "general.password" parameter is an empty string and has been ignored.',
      'The mdns service interface "" was not found, so the setting has been ignored.',
      'The "general.regtype" parameter is an empty string and has been ignored.',
      'Invalid general missing_port_dacp_scan_interval_seconds setting "-1.000000". ' \
        'It should be between 0.0 and 300.0, inclusive. The setting remains at 2.000000 seconds.'
    ], settings.diagnostics_log.map(&:message)
  end

  def test_fatal_port_validation_retains_only_the_preceding_diagnostics
    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { name = ""; port = -1; password = ""; };')
    end

    assert_equal 'Invalid port number  "-1". It should be between 0 and 65535, default is 7000', error.message
    assert_equal [:warning], error.preceding_diagnostics.map(&:kind)
    assert_equal ['The "general.name" parameter is an empty string and has been ignored.'],
                 error.preceding_diagnostics.map(&:message)
    assert_empty load("").diagnostics_log
  end

  def test_environment_owns_hardware_and_version_values
    address = [0, 1, 2, 3, 4, 5]
    firmware = +"initial"
    environment = Shairport2::ConfigurationEnvironment.new(hardware_address: address, firmware_version: firmware)
    address[0] = 10
    firmware.replace("changed")

    settings = load("", environment: environment).network
    assert_equal [0, 1, 2, 3, 4, 5], settings.hw_addr
    assert_equal "00:01:02:03:04:05", settings.airplay_device_id
    assert_equal "initial", settings.firmware_version
  end

  def test_hardware_address_contains_exactly_six_octets
    [[1, 2], [0, 1, 2, 3, 4, 256], [0, 1, 2, 3, 4, -1]].each do |address|
      assert_raises(ArgumentError) { Shairport2::ConfigurationEnvironment.new(hardware_address: address) }
    end
  end

  private

  def load(contents, environment: configuration_environment)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "receiver.conf")
      File.write(path, contents)
      options = Shairport2::StartupOptions.parse(["--check-config", "--config", path])
      Shairport2::ConfigurationLoader.load(options, default_path: "unused.conf", environment: environment)
    end
  end

  def configuration_environment
    Shairport2::ConfigurationEnvironment.new(
      hostname: "receiver.local", package_version: "1.2.3", detailed_version: "1.2.3-test",
      firmware_version: "test-firmware", hardware_address: [0, 1, 2, 3, 4, 5], endianness: :big,
      timing_interface_name: "/test-nqptp", interface_index: ->(name) { name == "test0" ? 7 : 0 }
    )
  end
end
