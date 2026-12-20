require "minitest/autorun"
require "shairport2/timing/rtp_clock"

class RtpClockTest < Minitest::Test
  Timing = Shairport2::Timing

  def setup
    @clock = Timing::RtpClock.new
  end

  def reading(id, offset: 100_000_000, start: 0, time: 1_000_000_000)
    sample = Timing::ClockSample.new(id, time, offset, start)
    Timing::ClockReading.new(:clock_ok, sample)
  end

  def anchor(now: 1_000_000_000, frame: 100)
    @clock.set_anchor(7, frame, 9_000_000_000, now)
  end

  def test_missing_anchor_prevents_conversions
    assert_equal :clock_no_anchor_info, @clock.status
    assert_equal :clock_no_anchor_info, @clock.observe(reading(7), 1_000_000_000)
    assert_nil @clock.anchor_frame(44_100, 0.0)
    assert_nil @clock.local_time_for_frame(100, 44_100, 0.0)
    assert_nil @clock.frame_for_local_time(1_000_000_000, 44_100, 0.0)
  end

  def test_mastership_validity_includes_exact_boundary
    anchor
    assert_equal :clock_not_valid, @clock.observe(reading(7, start: 600_000_001), 1_000_000_000)
    assert_equal :clock_not_valid, @clock.observe(reading(7, start: 800_000_000), 1_000_000_000)
    assert_nil @clock.local_time_for_frame(100, 44_100, 0.0)
    assert_equal :clock_ok, @clock.observe(reading(7, start: 600_000_000), 1_000_000_000)
  end

  def test_valid_anchor_converts_frames_and_times_with_latency
    anchor
    assert_equal :clock_ok, @clock.observe(reading(7, start: 600_000_000), 1_000_000_000)
    assert_equal 100, @clock.anchor_frame(44_100, 0.0)
    assert_equal (100 - 4410) & 0xffffffff, @clock.anchor_frame(44_100, 0.1)
    assert_equal 9_900_000_000, @clock.local_time_for_frame(44_200, 44_100, 0.0)
    assert_equal 44_200, @clock.frame_for_local_time(9_900_000_000, 44_100, 0.0)
    assert_equal 9_000_000_000, @clock.local_time_for_frame(100, 48_000, 0.1)
    assert_nil @clock.local_time_for_frame(100, 0, 0.0)
    assert_nil @clock.frame_for_local_time(1_000_000_000, 0, 0.0)
  end

  def test_frame_wraparound_preserves_conversion_rounding
    anchor(now: 7_000_000_000, frame: 0xffffffff - 10)
    @clock.observe(reading(7, start: 600_000_000, time: 7_000_000_000), 7_000_000_000)
    assert_equal 8_900_453_514, @clock.local_time_for_frame(9, 44_100, 0.0)
    assert_equal 8, @clock.frame_for_local_time(8_900_453_514, 44_100, 0.0)
    assert_equal 8_899_977_325, @clock.local_time_for_frame(0xffffffff - 11, 44_100, 0.0)
  end

  def test_changed_master_uses_fallback_then_new_clock_offset_and_retains_anchor_when_unready
    anchor
    @clock.observe(reading(7), 1_000_000_000)
    assert_equal :clock_ok, @clock.observe(reading(8, offset: 300_000_000, start: 1_000_000_000), 4_000_000_000)
    assert_equal 8_900_000_000, @clock.local_time_for_frame(100, 44_100, 0.0)
    assert_equal :clock_ok, @clock.observe(reading(8, offset: 300_000_000, start: 5_000_000_000), 6_000_000_001)
    @clock.observe(reading(8, offset: 400_000_000, start: 5_000_000_000), 6_100_000_000)
    assert_equal 8_800_000_000, @clock.local_time_for_frame(100, 44_100, 0.0)
    assert_equal :clock_not_ready, @clock.observe(Timing::ClockReading.new(:clock_not_ready, nil), 6_200_000_000)
    assert_equal 100, @clock.anchor_frame(44_100, 0.0)
    assert_nil @clock.local_time_for_frame(100, 44_100, 0.0)
    @clock.reset
    assert_equal :clock_no_anchor_info, @clock.status
    assert_nil @clock.anchor_frame(44_100, 0.0)
  end

  def test_replacing_anchor_invalidates_old_timing_information
    anchor
    @clock.observe(reading(7), 1_000_000_000)
    @clock.set_anchor(7, 500, 9_100_000_000, 2_000_000_000)
    assert_nil @clock.anchor_frame(44_100, 0.0)
    assert_equal :clock_not_valid, @clock.observe(reading(8, offset: 300_000_000), 2_000_000_000)
  end

  def test_mastership_window_boundary_retains_fallback_offset
    anchor
    @clock.observe(reading(7), 1_000_000_000)
    @clock.observe(reading(8, offset: 300_000_000, start: 5_000_000_000), 6_000_000_000)
    @clock.observe(reading(7, offset: 200_000_000), 6_100_000_000)
    assert_equal 8_800_000_000, @clock.local_time_for_frame(100, 44_100, 0.0)
  end
end
