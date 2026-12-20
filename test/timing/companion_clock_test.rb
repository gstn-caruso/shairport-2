require "minitest/autorun"
require "socket"
require "shairport2/timing/companion_clock"

class CompanionClockTest < Minitest::Test
  Timing = Shairport2::Timing
  Sample = Timing::ClockSample

  def setup
    @published = []
    @awakened = []
    @clock = Timing::CompanionClock.new(name: "/nqptp-test",
      publish: ->(sample) { @published << sample },
      awaken: ->(peer, family, priority1, priority2) { @awakened << [peer, family, priority1, priority2] })
  end

  def control(command, time = 1_000_000_000)
    @clock.control("/nqptp-test #{command}\0", time)
  end

  def announce(grandmaster: 42, clock: 42, peer: "127.0.0.2", time: 1_000_000_000)
    bytes = "\0".b * 64
    bytes[0, 4] = [0x1b, 2, bytes.size].pack("CCn")
    bytes[20, 8] = [clock].pack("Q>")
    bytes[47, 1] = [248].pack("C")
    bytes[52, 1] = [248].pack("C")
    bytes[53, 8] = [grandmaster].pack("Q>")
    @clock.receive(bytes, peer, time)
  end

  def follow(time, origin, correction: 0, peer: "127.0.0.2")
    bytes = "\0".b * 44
    bytes[0, 4] = [0x18, 2, bytes.size].pack("CCn")
    bytes[8, 8] = [(correction * 65536)].pack("q>")
    seconds, nanos = origin.divmod(1_000_000_000)
    bytes[34, 10] = [seconds >> 32, seconds & 0xffffffff, nanos].pack("nNN")
    @clock.receive(bytes, peer, time)
  end

  def start
    control("T 127.0.0.2 127.0.0.3")
    control("B")
    announce
  end

  def test_first_peer_is_the_only_clock_and_publishes_the_first_valid_sample
    start
    follow(1_000_000_000, 10_000_000_000, peer: "127.0.0.3")
    assert_empty @published
    follow(1_000_000_000, 10_000_000_000)
    assert_equal Sample.new(42, 1_000_000_000, 9_000_000_000, 1_000_000_000), @published.last
    assert_equal [["127.0.0.2", Socket::AF_INET, 248, 248]], @awakened
    control("T")
    assert_equal Sample.new(0, 0, 0, 0), @published.last
  end

  def test_switching_peer_restarts_mastership_only_when_the_new_peer_publishes
    start
    follow(1_000_000_000, 10_000_000_000)
    control("T 127.0.0.3")
    follow(1_125_000_000, 10_125_000_000)
    assert_equal 1, @published.size
    announce(grandmaster: 43, peer: "127.0.0.3")
    follow(1_125_000_000, 10_125_000_000, peer: "127.0.0.3")
    assert_equal Sample.new(43, 1_125_000_000, 9_000_000_000, 1_125_000_000), @published.last
  end

  def test_positive_and_clamped_negative_jitter_after_warmup_and_master_change
    start
    follow(1_000_000_000, 10_000_000_000)
    follow(1_125_000_000, 10_126_000_000)
    assert_equal Sample.new(42, 1_125_000_000, 9_001_000_000, 1_000_000_000), @published.last
    follow(1_250_000_000, 10_249_000_000)
    assert_equal 9_001_000_000, @published.last.local_to_master_time_offset
    follow(2_250_000_000, 11_270_000_000)
    assert_equal 9_002_187_500, @published.last.local_to_master_time_offset
    follow(2_375_000_000, 11_300_000_000)
    assert_equal 9_002_177_735, @published.last.local_to_master_time_offset
    announce(grandmaster: 43)
    follow(2_500_000_000, 12_500_000_000)
    assert_equal Sample.new(43, 2_500_000_000, 10_000_000_000, 2_500_000_000), @published.last
  end

  def test_follow_up_signed_correction_and_sync_do_not_share_a_correction_field
    start
    sync = "\0".b * 44
    sync[0, 4] = [0x10, 2, 44].pack("CCn")
    sync[8, 8] = [65536 * 1000].pack("q>")
    @clock.receive(sync, "127.0.0.2", 1_000_000_000)
    follow(1_000_000_000, 10_000_000_000, correction: 100)
    assert_equal 9_000_000_100, @published.last.local_to_master_time_offset

    control("T")
    start
    follow(2_000_000_000, 11_000_000_000, correction: -100)
    assert_equal 8_999_999_900, @published.last.local_to_master_time_offset
  end

  def test_pause_and_brief_resume_preserve_mastership_even_with_repeated_peer
    start
    follow(1_000_000_000, 10_000_000_000)
    control("P", 1_100_000_000)
    follow(1_125_000_000, 10_125_000_000)
    assert_equal Sample.new(42, 1_125_000_000, 9_000_000_000, 1_000_000_000), @published.last
    control("E", 1_200_000_000)
    follow(1_250_000_000, 10_250_000_000)
    assert_equal Sample.new(0, 0, 0, 0), @published.last
    control("T 127.0.0.2 127.0.0.4", 1_300_000_000)
    control("B", 1_400_000_000)
    announce
    follow(1_500_000_000, 10_500_000_000)
    assert_equal Sample.new(42, 1_500_000_000, 9_000_000_000, 1_000_000_000), @published.last
  end

  def test_expired_resume_after_a_repeated_peer_discards_one_sample_before_reset
    start
    follow(1_000_000_000, 10_000_000_000)
    control("E", 1_200_000_000)
    control("T 127.0.0.2", 1_300_000_000)
    control("B", 4_000_000_000)
    follow(4_125_000_000, 15_125_000_000)
    assert_equal Sample.new(42, 1_000_000_000, 9_000_000_000, 1_000_000_000), @published.last
    follow(4_250_000_000, 15_250_000_000)
    assert_equal Sample.new(42, 4_250_000_000, 11_000_000_000, 4_250_000_000), @published.last
  end

  def test_repeated_active_peer_keeps_smoothing_after_expiration
    start
    follow(1_000_000_000, 10_000_000_000)
    follow(1_125_000_000, 10_126_000_000)
    control("T 127.0.0.2", 7_000_000_000)
    announce
    follow(7_125_000_000, 16_124_000_000)
    assert_equal Sample.new(42, 7_125_000_000, 9_000_992_188, 1_000_000_000), @published.last
  end

  def test_repeated_peer_at_or_after_expiration_starts_fresh_mastership
    [3_450_000_000, 4_000_000_000].each do |time|
      start
      follow(1_000_000_000, 10_000_000_000)
      control("E", 1_200_000_000)
      control("T 127.0.0.2", time)
      control("B", time)
      announce
      follow(time + 125_000_000, time + 11_125_000_000)
      assert_equal Sample.new(42, time + 125_000_000, 11_000_000_000, time + 125_000_000), @published.last
      control("T", time + 250_000_000)
    end
  end

  def test_follow_up_before_announcement_does_not_publish
    control("T 127.0.0.2")
    control("B")
    follow(1_000_000_000, 10_000_000_000)
    assert_empty @published
  end

  def test_malformed_controls_preserve_the_existing_group
    start
    follow(1_000_000_000, 10_000_000_000)
    ["X", "B extra", "T invalid", "T 127.0.0.3 invalid", "T ", "T  127.0.0.3", "T 127.0.0.3 "].each do |command|
      control(command)
    end
    @clock.control("/other T 127.0.0.3\0", 1_100_000_000)
    @clock.control("/nqptp-test T 127.0.0.3", 1_100_000_000)
    @clock.control("/nqptp-test T 127.0.0.3\0garbage\0", 1_100_000_000)
    follow(1_125_000_000, 10_125_000_000)
    assert_equal Sample.new(42, 1_125_000_000, 9_000_000_000, 1_000_000_000), @published.last
  end

  def test_truncated_and_wrong_version_packets_do_not_publish
    start
    (0...44).each do |length|
      bytes = "\0".b * length
      bytes[0, 4] = [0x18, 2, length].pack("CCn") if length >= 4
      @clock.receive(bytes, "127.0.0.2", 1_000_000_000)
    end
    bytes = "\0".b * 44
    bytes[0, 4] = [0x18, 1, 44].pack("CCn")
    @clock.receive(bytes, "127.0.0.2", 1_000_000_000)
    bytes[0, 4] = [0x18, 2, 43].pack("CCn")
    @clock.receive(bytes, "127.0.0.2", 1_000_000_000)
    assert_empty @published
  end

  def test_silent_clock_is_awakened_on_first_and_third_announcement
    start
    announce
    announce
    assert_equal 1, @awakened.size
    assert_equal 1_050_000_000, @clock.broadcast(1_000_000_000)
    assert_equal 2, @awakened.size
    @clock.broadcast(1_050_000_000)
    assert_equal 2, @awakened.size
  end
end
