require "minitest/autorun"
require "shairport2/timing/playback_sync"

class PlaybackSyncTest < Minitest::Test
  Timing = Shairport2::Timing

  def setup
    @sync = Timing::PlaybackSync.new
  end

  def observation(**values)
    Timing::SyncObservation.new(**{
      expected_frame_time: 1_000_000_000, dac_measurement_time: 1_000_000_000, measured: true,
      timestamp: 1000, input_rate: 1000, output_rate: 1000, block_frames: 512, play_number: 20
    }.merge(values))
  end

  def policy(enabled: true, tolerance: 0, resync_threshold: 0)
    Timing::SyncPolicy.new(enabled: enabled, tolerance_ns: tolerance, resync_threshold_seconds: resync_threshold)
  end

  def test_initial_frame_error_creates_prefix_skip_without_correction
    initial = @sync.observe(observation(expected_frame_time: 999_000_000, first_frame: true,
      input_rate: 44_100, output_rate: 44_100, block_frames: 352, play_number: 1), policy(enabled: false))
    assert_equal 44, initial.error_frames
    assert_equal 0, initial.correction_frames
    assert_equal Timing::PrefixDiscard.new(44, true), @sync.skip_from(352)
  end

  def test_retained_frames_affect_only_the_following_measurement
    first = @sync.observe(observation(retained_frames: 17, measurement_duration: 2_000_000), policy)
    assert_equal 0, first.error_frames
    retained = @sync.observe(observation, policy)
    assert_equal 17, retained.error_frames
    assert_equal 17_000_000, retained.error_ns
    assert_equal 0, @sync.observe(observation, policy).error_frames
  end

  def test_unavailable_measurements_and_zero_rates_do_not_correct_or_retain_frames
    assert_equal 0, @sync.observe(observation(measured: false, retained_frames: 17), policy).correction_frames
    assert_equal 0, @sync.observe(observation, policy).error_frames
    assert_equal 0, @sync.observe(observation(output_rate: 0), policy).correction_frames
  end

  def test_initial_early_frames_create_silence_and_late_frames_consume_prefix
    early = @sync.observe(observation(first_frame: true, expected_frame_time: 1_005_000_000), policy(enabled: false))
    assert_equal 5, early.silence_frames
    assert_equal 0, early.error_frames
    late = @sync.observe(observation(first_frame: true, expected_frame_time: 900_000_000), policy(enabled: false))
    assert_equal 100, late.error_frames
    assert_equal Timing::PrefixDiscard.new(30, false), @sync.skip_from(30)
    assert_equal Timing::PrefixDiscard.new(30, false), @sync.skip_from(30)
    assert_equal Timing::PrefixDiscard.new(40, true), @sync.skip_from(100)
    assert_equal Timing::PrefixDiscard.new(0, true), @sync.skip_from(100)
  end

  def test_timestamp_gap_converts_between_input_and_output_rates
    @sync.observe(observation(timestamp_gap: -352, input_rate: 44_100, output_rate: 48_000), policy(enabled: false))
    assert_equal 200, @sync.skip_from(200).frames
    assert_equal 183, @sync.skip_from(200).frames
  end

  def test_subsequent_frame_error_adds_prefix_skip_during_initial_sync
    @sync.observe(observation(first_frame: true), policy(enabled: false))
    assert_equal 0, @sync.skip_from(352).frames
    @sync.observe(observation(expected_frame_time: 999_000_000), policy(enabled: false))
    assert_equal 1, @sync.skip_from(352).frames
  end

  def test_corrections_begin_at_play_twenty_only_when_sync_is_enabled
    first = observation(expected_frame_time: 998_000_000, play_number: 19)
    assert_equal 0, @sync.observe(first, policy(tolerance: 1_000_000)).correction_frames
    second = first.with(play_number: 20)
    assert_equal(-1, @sync.observe(second, policy(tolerance: 1_000_000)).correction_frames)
    assert_equal 0, @sync.observe(second, policy(enabled: false, tolerance: 1_000_000, resync_threshold: 1e-9)).correction_frames
  end

  def test_both_error_signs_require_forty_samples_and_strictly_exceeded_threshold
    [-1, 1].each do |sign|
      @sync.reset_for_play
      sample = observation(expected_frame_time: 1_000_000_000 - sign * 2_000_000)
      39.times { refute @sync.observe(sample, policy(tolerance: 2_000_000, resync_threshold: 0.001999999)).drop_packet }
      exact = @sync.observe(sample, policy(tolerance: 2_000_000, resync_threshold: 0.002))
      assert_equal 0, exact.correction_frames
      refute exact.drop_packet
      assert_equal 0, exact.window_spread_ns
      exceeded = @sync.observe(sample, policy(tolerance: 1_999_999, resync_threshold: 0.001999999))
      assert exceeded.drop_packet
      assert_equal sign.negative?, exceeded.resync_next
      assert_equal(-sign, exceeded.correction_frames)
    end
  end

  def test_window_spread_and_correction_use_strict_tolerance_boundary
    [4_000_000, 2_000_000, 6_000_000, 3_000_000].each do |error|
      current = @sync.observe(observation(expected_frame_time: 1_000_000_000 - error), policy(tolerance: 3_500_000))
      next unless error == 3_000_000

      assert_equal 1_000_000, current.window_spread_ns
      assert_equal 0, current.correction_frames
    end
    assert_equal(-1, @sync.observe(observation(expected_frame_time: 997_000_000), policy(tolerance: 3_499_999)).correction_frames)
  end

  def test_first_frame_and_rate_changes_preserve_history_until_play_reset
    sample = observation(expected_frame_time: 998_000_000)
    40.times { @sync.observe(sample, policy(tolerance: 1_000_000)) }
    @sync.observe(sample.with(first_frame: true), policy(tolerance: 1_000_000, resync_threshold: 0.001))
    assert_equal 2, @sync.skip_from(352).frames
    faster = sample.with(input_rate: 2000, output_rate: 2000)
    assert @sync.observe(faster, policy(tolerance: 1_000_000, resync_threshold: 0.001)).drop_packet
    negative = faster.with(expected_frame_time: 1_002_000_000)
    refute @sync.observe(negative, policy(tolerance: 1_000_000, resync_threshold: 0.001)).drop_packet
    @sync.reset_for_play
    refute @sync.observe(negative, policy(tolerance: 1_000_000, resync_threshold: 0.001)).drop_packet
  end

  def test_nanosecond_wraparound_preserves_frame_error
    sample = observation(expected_frame_time: (1 << 64) - 500_000, dac_measurement_time: 500_000)
    decision = @sync.observe(sample, policy(tolerance: 1_000_000))
    assert_equal 1_000_000, decision.error_ns
    assert_equal 1, decision.error_frames
  end
end
