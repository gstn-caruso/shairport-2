require "minitest/autorun"
require "socket"
require "stringio"
require "shairport2"

class SystemEnvironmentTest < Minitest::Test
  Interface = Struct.new(:name, :flags, :ifindex, :addr)
  Address = Struct.new(:afamily, :to_sockaddr)

  def test_configuration_check_does_not_scan_for_hardware_address
    provider = environment(interfaces: -> { flunk "check-config must not scan for hardware addresses" })

    settings = provider.call(Shairport2::StartupOptions.parse(["--check-config"]))

    assert_equal [0, 0, 0, 0, 0, 0], settings.hardware_address
    assert_equal "test.local", settings.hostname
    assert_equal "7.1.0", settings.package_version
    assert_equal "v7.1.0-test", settings.firmware_version
    assert_equal "v7.1.0-test-AirPlay2-smi10-OpenSSL-Avahi-PulseAudio-sysconfdir:/etc", settings.detailed_version
  end

  def test_receive_selects_first_running_non_loopback_packet_address_and_resolves_interface_indices
    interfaces = [
      interface("lo", 1, Socket::IFF_UP | Socket::IFF_RUNNING | Socket::IFF_LOOPBACK, [1, 1, 1, 1, 1, 1]),
      interface("down", 2, Socket::IFF_UP, [2, 2, 2, 2, 2, 2]),
      interface("eth0", 3, Socket::IFF_UP | Socket::IFF_RUNNING, [0, 1, 2, 3, 4, 5]),
      interface("eth1", 4, Socket::IFF_UP | Socket::IFF_RUNNING, [3, 3, 3, 3, 3, 3])
    ]
    provider = environment(interfaces: -> { interfaces })

    settings = provider.call(Shairport2::StartupOptions.parse([]))

    assert_equal [0, 1, 2, 3, 4, 5], settings.hardware_address
    assert_equal 3, settings.interface_index.call("eth0")
    assert_equal 0, settings.interface_index.call("missing")
  end

  def test_hardware_address_wait_is_bounded_and_warns_when_no_interface_appears
    stderr = StringIO.new
    time = 0.0
    provider = environment(interfaces: -> { [] }, clock: -> { time }, wait: ->(seconds) { time += seconds }, stderr: stderr)

    settings = provider.call(Shairport2::StartupOptions.parse([]))

    assert_equal [0, 0, 0, 0, 0, 0], settings.hardware_address
    assert_operator time, :>=, 10.0
    assert_operator time, :<, 10.2
    assert_equal "Can't create a device ID -- no valid MAC address can be found.\n", stderr.string
  end

  private

  def environment(**dependencies)
    version = Shairport2::ProgramVersion.new(package_version: "7.1.0", source_version: "v7.1.0-test", sysconfdir: "/etc")
    Shairport2::SystemEnvironment.new(version: version, hostname: -> { "test.local" }, **dependencies)
  end

  def interface(name, index, flags, bytes)
    sockaddr = "\0" * 11 + bytes.size.chr + bytes.pack("C*")
    Interface.new(name, flags, index, Address.new(Socket::AF_PACKET, sockaddr))
  end
end
