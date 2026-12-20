require "minitest/autorun"
require "shairport2/monitoring/playback_statistics"

class PlaybackStatisticsTest < Minitest::Test
  Monitoring = Shairport2::Monitoring

  def setup
    @statistics = Monitoring::PlaybackStatistics.new
  end

  def test_input_rate_warmup_and_timestamp_wraparound
    refute @statistics.has_arrivals?
    @statistics.record_arrival(100, 10, :too_late)
    assert_equal 1, @statistics.snapshot.too_late
    (2..499).each { |count| @statistics.record_arrival(count * 1_000_000, count, :in_order) }
    refute @statistics.snapshot.input_rate_available
    @statistics.record_arrival(500_000_000, 0xfffffff0, :in_order)
    @statistics.record_arrival(501_000_000, 28, :in_order)
    assert_equal 501, @statistics.snapshot.packets
    assert @statistics.snapshot.input_rate_available
    assert_equal 44_000, @statistics.snapshot.input_frames_per_second
    @statistics.reset_input_epoch
    assert @statistics.has_arrivals?
    refute @statistics.snapshot.input_rate_available
    assert_equal 501, @statistics.snapshot.packets
  end

  def test_input_rate_can_begin_on_the_510th_arrival_but_not_later
    509.times { |count| @statistics.record_arrival(count, count, :ahead) }
    @statistics.record_arrival(510, 10, :in_order)
    refute @statistics.snapshot.input_rate_available
    @statistics.record_arrival(1_000_000_510, 44_110, :in_order)
    assert_equal 44_100, @statistics.snapshot.input_frames_per_second
    @statistics.reset_for_play
    510.times { |count| @statistics.record_arrival(count, count, :too_late) }
    @statistics.record_arrival(511, 511, :in_order)
    @statistics.record_arrival(512, 512, :in_order)
    refute @statistics.snapshot.input_rate_available
  end

  def test_interval_consumes_measurements_once_and_preserves_session_counters
    @statistics.record_arrival(1, 1, :first)
    assert_equal 1, @statistics.record_playback_attempt(1_000_000_000).play_number
    assert @statistics.has_playback_since_flush?
    assert @statistics.observe_frame(7)
    @statistics.record_sync(2_000_000)
    @statistics.record_submitted(8000, 10, -1)
    refute @statistics.interval_due?(1000)
    assert_nil @statistics.take_interval_if_due(1000)
    @statistics.record_submitted(1, -2, 1)
    assert @statistics.interval_due?(1000)
    interval = @statistics.take_interval_if_due(1000)
    assert_equal [8001, 2, 1, 1, true, 7, 0], [interval.frames, interval.measurements, interval.packets, interval.play_number,
                                                   interval.has_observed_frame, interval.minimum_buffer_occupancy, interval.corrections]
    assert_in_delta 4.0, interval.average_sync_error_ms
    assert_in_delta 1.0, interval.average_window_ms
    assert_in_delta 2_000_000.0 / 8001, interval.absolute_corrections_ppm
    assert_equal 0, interval.corrections_ppm
    assert_nil @statistics.take_interval_if_due(1000)
    @statistics.reset_input_epoch
    refute @statistics.has_playback_since_flush?
    refute @statistics.observe_frame(9)
    @statistics.record_playback_attempt(2_000_000_000)
    assert_equal 2, @statistics.session_summary(3_000_000_000).elapsed_seconds
  end

  def test_output_rate_validity_and_reset_baseline
    reading = Monitoring::OutputReading
    @statistics.record_output_reading(reading.new(0, 1_000_000_000, 2_000_000_000, 10, 100))
    refute @statistics.snapshot.output_rate_available
    @statistics.record_output_reading(reading.new(0, 2_000_000_000, 3_000_000_000, 10, 44_200))
    assert @statistics.snapshot.output_rate_available
    assert_equal 44_100, @statistics.snapshot.raw_output_frames_per_second
    assert_equal 44_100, @statistics.snapshot.corrected_output_frames_per_second
    @statistics.record_output_reading(reading.new(0, 2_000_000_000, 2_000_000_000, 10, 44_200))
    refute @statistics.snapshot.output_rate_available
    @statistics.record_output_reading(reading.new(1, 3_000_000_000, 4_000_000_000, 10, 90_000))
    refute @statistics.snapshot.output_rate_available
    @statistics.record_output_reading(reading.new(0, 4_000_000_000, 6_000_000_000, 10, 134_100))
    assert_equal 44_100, @statistics.snapshot.raw_output_frames_per_second
    assert_equal 22_050, @statistics.snapshot.corrected_output_frames_per_second
  end

  def test_concurrent_counters_minima_zero_frames_and_reset_for_play
    @statistics.observe_buffered_bytes(20_000)
    @statistics.observe_buffered_bytes(12_000)
    @statistics.record_dac_queue(17)
    workers = [Thread.new { 1000.times { @statistics.record_missing_playback } }, Thread.new { 1000.times { @statistics.record_resend_requested } }]
    workers.each(&:join)
    snapshot = @statistics.snapshot
    assert_equal [1000, 1000, 12000, 17], [snapshot.missing, snapshot.resends, snapshot.minimum_buffered_bytes, snapshot.minimum_dac_queue]
    @statistics.record_playback_attempt(3_000_000_000)
    @statistics.record_submitted(0, 99, 20)
    assert_equal 0, @statistics.snapshot.measurements
    @statistics.record_arrival(0, 0, :late)
    assert_equal 1, @statistics.snapshot.late
    @statistics.observe_frame(12)
    @statistics.reset_for_play
    refute @statistics.has_arrivals?
    refute @statistics.has_playback_since_flush?
    refute @statistics.session_summary(0).has_observed_frame
  end
end
