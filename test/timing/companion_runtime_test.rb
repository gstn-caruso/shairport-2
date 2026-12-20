require "minitest/autorun"
require "securerandom"
require "socket"
require "shairport2/timing/companion_runtime"
require "shairport2/timing/control_client"

class CompanionRuntimeTest < Minitest::Test
  Timing = Shairport2::Timing

  def setup
    @name = "/shairport2-companion-#{Process.pid}-#{SecureRandom.hex(8)}"
    @now = 1_000_000_000
    @runtime = Timing::CompanionRuntime.new(name: @name, ptp_address: "127.0.0.2", control_address: "127.0.0.2",
      event_port: 0, general_port: 0, control_port: 0,
      clock: -> { @now }, sleep_for: ->(_seconds) {}, clock_id: 123)
    @reader = Timing::SharedClockMemory.open(name: @name)
    @sender = UDPSocket.new
    @sender.bind("127.0.0.3", @runtime.general_port)
    @control = Timing::ControlClient.new(name: @name, host: "127.0.0.2", port: @runtime.control_port)
  end

  def teardown
    @sender&.close
    @reader&.close
    @runtime&.close
  end

  def control(command)
    @control.send_message(command)
    @runtime.poll_once(50)
  end

  def announce
    bytes = Timing::PtpPacket.awakening_announcement(42, 248, 248)
    @sender.send(bytes, 0, "127.0.0.2", @runtime.general_port)
    @runtime.poll_once(50)
  end

  def follow(origin, sender: @sender)
    seconds, nanos = origin.divmod(1_000_000_000)
    bytes = "\0".b * 44
    bytes[0, 4] = [0x18, 2, 44].pack("CCn")
    bytes[34, 10] = [seconds >> 32, seconds & 0xffffffff, nanos].pack("nNN")
    sender.send(bytes, 0, "127.0.0.2", @runtime.general_port)
    @runtime.poll_once(50)
  end

  def test_real_udp_control_and_ptp_publish_an_smi10_sample
    assert_equal :clock_no_master, @reader.read.status
    control("T 127.0.0.3")
    control("B")
    announce
    follow(10_000_000_000)
    assert_equal Timing::ClockSample.new(42, @now, 9_000_000_000, @now), @reader.read.sample
    assert IO.select([@sender], nil, nil, 1), "missing wakeup announcement"
    first = Timing::PtpPacket.parse(@sender.recv(64))
    assert_equal [123, 247, 248, 123], [first.clock_id, first.priority1, first.priority2, first.grandmaster_id]
    assert IO.select([@sender], nil, nil, 1), "missing second wakeup announcement"
    second = Timing::PtpPacket.parse(@sender.recv(64))
    assert_equal [123, 249, 248, 123], [second.clock_id, second.priority1, second.priority2, second.grandmaster_id]
    control("P")
    assert_equal :clock_ok, @reader.read.status
    control("E")
    @now += 125_000_000
    follow(10_125_000_000)
    assert_equal :clock_no_master, @reader.read.status
    control("B")
    @now += 125_000_000
    follow(10_250_000_000)
    assert_equal Timing::ClockSample.new(42, @now, 9_000_000_000, 1_000_000_000), @reader.read.sample
    control("T")
    assert_equal :clock_no_master, @reader.read.status
  end

  def test_rejects_wrong_source_port_and_oversized_datagrams
    control("T 127.0.0.3")
    control("B")
    announce
    UDPSocket.open do |other|
      other.bind("127.0.0.3", 0)
      follow(10_000_000_000, sender: other)
    end
    assert_equal :clock_no_master, @reader.read.status
    @sender.send("\0" * 5000, 0, "127.0.0.2", @runtime.general_port)
    @runtime.poll_once(50)
    assert_equal :clock_no_master, @reader.read.status
    follow(10_000_000_000)
    assert_equal :clock_ok, @reader.read.status
  end

  def test_shutdown_and_restart_preserve_old_mapping_until_the_reader_reopens
    control("T 127.0.0.3")
    control("B")
    announce
    follow(10_000_000_000)
    ports = [@runtime.event_port, @runtime.general_port, @runtime.control_port]
    @runtime.close
    assert_raises(Errno::ENOENT) { Timing::SharedClockMemory.open(name: @name) }
    @runtime = Timing::CompanionRuntime.new(name: @name, ptp_address: "127.0.0.2", control_address: "127.0.0.2",
      event_port: ports[0], general_port: ports[1], control_port: ports[2])
    assert_equal :clock_ok, @reader.read.status
    @reader.close
    @reader = Timing::SharedClockMemory.open(name: @name)
    assert_equal :clock_no_master, @reader.read.status
  end
end

class CompanionStartupConflictTest < Minitest::Test
  Timing = Shairport2::Timing

  def setup
    @name = "/shairport2-conflict-#{Process.pid}-#{SecureRandom.hex(8)}"
  end

  def test_required_udp_conflict_releases_earlier_bindings
    UDPSocket.open do |event|
      event.bind("127.0.0.2", 0)
      event_port = event.addr[1]
      event.close
      UDPSocket.open do |conflict|
        conflict.bind("127.0.0.2", 0)
        assert_raises(Errno::EADDRINUSE) do
          Timing::CompanionRuntime.new(name: @name, ptp_address: "127.0.0.2", control_address: "127.0.0.2",
            event_port: event_port, general_port: conflict.addr[1], control_port: 0)
        end
      end
      UDPSocket.open { |released| released.bind("127.0.0.2", event_port) }
      assert_raises(Errno::ENOENT) { Timing::SharedClockMemory.open(name: @name) }
    end
  end

  def test_memory_conflict_does_not_remove_preexisting_memory_or_keep_ports_bound
    owner = Timing::SharedClockMemory.create(name: @name)
    sample = Timing::ClockSample.new(42, 100, 200, 50)
    owner.publish(sample)
    sockets = 3.times.map do
      socket = UDPSocket.new
      socket.bind("127.0.0.2", 0)
      socket
    end
    event_port, general_port, control_port = sockets.map { |socket| socket.addr[1] }
    sockets.each(&:close)
    assert_raises(Errno::EEXIST) do
      Timing::CompanionRuntime.new(name: @name, ptp_address: "127.0.0.2", control_address: "127.0.0.2",
        event_port: event_port, general_port: general_port, control_port: control_port)
    end
    assert_equal sample, owner.read.sample
    [event_port, general_port, control_port].each do |port|
      UDPSocket.open { |socket| socket.bind("127.0.0.2", port) }
    end
  ensure
    sockets&.each { |socket| socket.close unless socket.closed? }
    owner&.close
  end

  def test_ipv6_conflict_is_fatal_even_when_ipv4_can_bind
    conflict = UDPSocket.new(Socket::AF_INET6)
    conflict.setsockopt(Socket::IPPROTO_IPV6, Socket::IPV6_V6ONLY, 1)
    conflict.bind("::1", 0)
    port = conflict.addr[1]
    assert_raises(Errno::EADDRINUSE) do
      Timing::CompanionRuntime.new(name: @name, ptp_address: "localhost",
        event_port: 0, general_port: port, control_port: 0)
    end
    UDPSocket.open { |socket| socket.bind("127.0.0.1", port) }
    assert_raises(Errno::ENOENT) { Timing::SharedClockMemory.open(name: @name) }
  rescue Errno::EAFNOSUPPORT, Errno::EPROTONOSUPPORT
    skip "IPv6 UDP unavailable"
  ensure
    conflict&.close
  end

  def test_localhost_binds_both_families_and_accepts_ipv6_control
    runtime = Timing::CompanionRuntime.new(name: @name, ptp_address: "localhost",
      event_port: 0, general_port: 0, control_port: 0)
    conflict = UDPSocket.new(Socket::AF_INET6)
    conflict.setsockopt(Socket::IPPROTO_IPV6, Socket::IPV6_V6ONLY, 1)
    assert_raises(Errno::EADDRINUSE) { conflict.bind("::1", runtime.control_port) }
    UDPSocket.open do |socket|
      assert_raises(Errno::EADDRINUSE) { socket.bind("127.0.0.1", runtime.control_port) }
    end
    client = Timing::ControlClient.new(name: @name, host: "::1", port: runtime.control_port)
    owner_reader = Timing::SharedClockMemory.open(name: @name)
    File.open("/dev/shm#{@name}", "r+b") do |file|
      record = [42, 100, 200, 50].pack("Q4")
      file.pwrite(record, Timing::SharedClockMemory::Region.offset_of(:main))
      file.pwrite(record, Timing::SharedClockMemory::Region.offset_of(:secondary))
    end
    assert_equal :clock_ok, owner_reader.read.status
    client.send_message("T")
    runtime.poll_once(50)
    assert_equal :clock_no_master, owner_reader.read.status
  rescue Errno::EAFNOSUPPORT, Errno::EPROTONOSUPPORT
    skip "IPv6 UDP unavailable"
  ensure
    conflict&.close
    owner_reader&.close
    runtime&.close
  end
end
