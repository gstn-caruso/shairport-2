require "minitest/autorun"
require "securerandom"
require "socket"
require "shairport2/timing/receiver_clock_source"

class ReceiverClockSourceTest < Minitest::Test
  Timing = Shairport2::Timing

  def setup
    @name = "/shairport2-clock-source-#{Process.pid}-#{SecureRandom.hex(8)}"
    @control = UDPSocket.new
    @control.bind("127.0.0.1", 0)
    @source = Timing::ReceiverClockSource.new(name: @name, control_host: "127.0.0.1", control_port: @control.addr[1])
  end

  def teardown
    @source.close
    @control.close
    @writer&.close
  end

  def test_startup_clears_the_timing_group_and_accepts_version_10_without_a_master
    @writer = Timing::SharedClockMemory.create(name: @name)
    @source.start
    assert IO.select([@control], nil, nil, 1)
    assert_equal "#{@name} T\0", @control.recv(4096)
    assert_equal :clock_no_master, @source.read.status
    sample = Timing::ClockSample.new(42, 123, 100, 1)
    @writer.publish(sample)
    assert_equal sample, @source.read.sample
    @source.send_control("B")
    assert IO.select([@control], nil, nil, 1)
    assert_equal "#{@name} B\0", @control.recv(4096)
  end

  def test_missing_and_truncated_memory_fail_startup_with_nqptp_diagnostic
    error = assert_raises(Timing::ReceiverClockSource::Unavailable) { @source.start }
    assert_match(/NQPTP is required for AirPlay 2.*No such file/, error.message)
    @writer = Timing::SharedClockMemory.create(name: @name)
    File.truncate("/dev/shm#{@name}", 1)
    error = assert_raises(Timing::ReceiverClockSource::Unavailable) { @source.start }
    assert_match(/NQPTP is required for AirPlay 2.*Invalid argument/, error.message)
  end

  def test_incompatible_uninitialized_and_inconsistent_memory_are_rejected
    @writer = Timing::SharedClockMemory.create(name: @name)
    File.open("/dev/shm#{@name}", "r+b") do |file|
      file.pwrite([9].pack("S"), 0)
      error = assert_raises(Timing::ReceiverClockSource::Unavailable) { @source.start }
      assert_equal "NQPTP shared memory version 9 is incompatible; version 10 is required.", error.message
      file.pwrite([0].pack("S"), 0)
      error = assert_raises(Timing::ReceiverClockSource::Unavailable) { @source.start }
      assert_equal "NQPTP shared memory is not initialised or its clock data is inconsistent.", error.message
      file.pwrite([10].pack("S"), 0)
      file.pwrite([1].pack("Q"), Timing::SharedClockMemory::Region.offset_of(:main))
      assert_raises(Timing::ReceiverClockSource::Unavailable) { @source.start }
    end
  end

  def test_reader_remaps_on_explicit_reopen_after_companion_restart
    @writer = Timing::SharedClockMemory.create(name: @name)
    @source.start
    sample = Timing::ClockSample.new(42, 123, 100, 1)
    @writer.publish(sample)
    @writer.close
    @writer = Timing::SharedClockMemory.create(name: @name)
    @source.open
    assert_equal sample, @source.read.sample
    @source.close
    @source.open
    assert_equal :clock_no_master, @source.read.status
  end
end
