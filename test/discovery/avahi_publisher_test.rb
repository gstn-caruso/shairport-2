require "minitest/autorun"
require "dbus"
require "tmpdir"
require "timeout"
require "shairport2/discovery/avahi_publisher"
require "shairport2/configuration/configuration_loader"
require "shairport2/application/startup_options"
require "shairport2/application/device_identity"
require "shairport2/session/principal_session"

class AvahiPublisherTest < Minitest::Test
  Discovery = Shairport2::Discovery

  class FakeGroup < DBus::Object
    attr_reader :events
    attr_accessor :state

    def initialize
      super("/Client1/EntryGroup1")
      @events = Queue.new
      @state = 0
    end

    dbus_interface "org.freedesktop.Avahi.EntryGroup" do
      dbus_method :AddService, "in interface:i, in protocol:i, in flags:u, in name:s, in type:s, in domain:s, in host:s, in port:q, in txt:aay" do |*arguments|
        @events << [:add, arguments]
      end

      dbus_method :UpdateServiceTxt, "in interface:i, in protocol:i, in flags:u, in name:s, in type:s, in domain:s, in txt:aay" do |*arguments|
        @events << [:update, arguments]
      end

      dbus_method :Commit do
        @state = 2
        @events << [:commit]
      end

      dbus_method :Reset do
        @state = 0
        @events << [:reset]
      end

      dbus_method :GetState, "out state:i" do
        [@state]
      end

      dbus_method :Free do
        @events << [:free]
        @state = 0
      end
    end
  end

  class FakeServer < DBus::Object
    attr_accessor :state

    def initialize
      super("/")
      @state = 2
    end

    dbus_interface "org.freedesktop.Avahi.Server" do
      dbus_method :GetState, "out state:i" do
        [@state]
      end

      dbus_method :EntryGroupNew, "out path:o" do
        ["/Client1/EntryGroup1"]
      end

      dbus_method :GetAlternativeServiceName, "in old:s, out new:s" do |old|
        ["#{old} #2"]
      end
    end
  end

  def with_private_bus
    Dir.mktmpdir("shairport-dbus-") do |directory|
      reader, writer = IO.pipe
      address = "unix:path=#{directory}/bus"
      pid = Process.spawn("dbus-daemon", "--session", "--nofork", "--address=#{address}",
                          "--print-address=1", out: writer, err: File::NULL)
      writer.close
      Timeout.timeout(3) { reader.gets }
      reader.close
      yield address
    ensure
      if pid
        Process.kill("TERM", pid)
        Process.wait(pid)
      end
    end
  end

  def with_fake_avahi(address)
    bus = DBus::BusConnection.new(address)
    group = FakeGroup.new
    server = FakeServer.new
    bus.object_server.export(group)
    bus.object_server.export(server)
    bus.request_name("org.freedesktop.Avahi")
    stop = false
    worker = Thread.new do
      until stop
        bus.dispatch_message_queue if IO.select([bus.message_queue.socket], nil, nil, 0.02)
      end
    end
    yield group, server
  ensure
    stop = true
    worker&.join
    bus&.message_queue&.socket&.close
  end

  def network
    environment = Shairport2::ConfigurationEnvironment.new(hostname: "Receiver",
      hardware_address: [1, 2, 3, 4, 5, 6], firmware_version: "test")
    Shairport2::ConfigurationLoader.load(Shairport2::StartupOptions.parse([]),
      default_path: "/nonexistent/shairport2-discovery-test", environment: environment).network
  end

  def next_event(group)
    group.events.pop(timeout: 3) || flunk("No Avahi operation observed")
  end

  def test_register_update_collision_and_free_on_private_dbus
    with_private_bus do |address|
      with_fake_avahi(address) do |group, _server|
        settings = network
        identity = Shairport2::DeviceIdentity.from(settings)
        public_key = (0...32).to_a.pack("C*")
        publisher = Discovery::AvahiPublisher.new(network: settings, identity: identity, public_key: public_key,
                                                   address: address, poll_interval: 0.02)
        begin
          publisher.start
          first, second = [next_event(group), next_event(group)]
          assert_equal :add, first[0]
          assert_equal :add, second[0]
          assert_equal [-1, -1, 0, "Receiver", settings.regtype2, "", "", 7000], first[1].first(8)
          assert_equal [-1, -1, 0, "#{settings.ap1_prefix.pack('C*').unpack1('H*').upcase}@Receiver",
                        settings.regtype, "", "", 7000], second[1].first(8)
          assert_includes first[1].last.map { |value| value.pack("C*") }, "flags=0x4"
          assert_equal [:commit], next_event(group)
          publisher.update(Shairport2::Session::Advertisement.new(0x804, "group-test", true))
          update = next_event(group)
          assert_equal :update, update.first
          assert_equal settings.regtype2, update[1][4]
          txt = update[1].last.map { |bytes| bytes.pack("C*") }
          assert_includes txt, "flags=0x804"
          assert_includes txt, "gid=group-test"
          assert_includes txt, "gcgl=1"
          group.state = 3
          assert_equal [:reset], next_event(group)
          renamed = [next_event(group), next_event(group)]
          assert_equal "Receiver", renamed[0][1][3]
          assert_match(/ #2\z/, renamed[1][1][3])
          assert_includes renamed[1][1].last.map { |bytes| bytes.pack("C*") }, "sf=0x4"
          assert_equal [:commit], next_event(group)
        ensure
          publisher.close
        end
        assert_equal [:free], next_event(group)
        publisher.close
      end
    end
  end
  def test_waits_for_daemon_and_republishes_latest_snapshot_on_restart
    with_private_bus do |address|
      settings = network.with(interface: "lo", interface_index: 3)
      identity = Shairport2::DeviceIdentity.from(settings)
      publisher = Discovery::AvahiPublisher.new(network: settings, identity: identity, public_key: "x" * 32,
                                                 address: address, poll_interval: 0.02)
      begin
        publisher.start
        publisher.update(Shairport2::Session::Advertisement.new(0x404, "before-appearance", false))
        with_fake_avahi(address) do |group, server|
          airplay = next_event(group)
          raop = next_event(group)
          assert_equal 3, airplay[1][0]
          assert_equal 3, raop[1][0]
          assert_includes airplay[1].last.map { |bytes| bytes.pack("C*") }, "gid=before-appearance"
          assert_equal [:commit], next_event(group)
          server.state = 1
          assert_equal [:reset], next_event(group)
          server.state = 2
          assert_equal :add, next_event(group)[0]
          assert_equal :add, next_event(group)[0]
          assert_equal [:commit], next_event(group)
        end
        publisher.update(Shairport2::Session::Advertisement.new(0x804, "after-restart", true))
        with_fake_avahi(address) do |group, _server|
          airplay = next_event(group)
          assert_includes airplay[1].last.map { |bytes| bytes.pack("C*") }, "gid=after-restart"
          assert_equal :add, next_event(group)[0]
          assert_equal [:commit], next_event(group)
          publisher.close
          assert_equal [:free], next_event(group)
        end
      ensure
        publisher.close
      end
    end
  end
end
