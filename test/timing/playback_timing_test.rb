require "minitest/autorun"
require "shairport2/timing/playback_timing"

class PlaybackTimingTest < Minitest::Test
  Timing = Shairport2::Timing

  def setup
    @timing = Timing::PlaybackTiming.new
  end

  def preroll(start, now: 1_000_000_000, first_frame_time: nil, has_delay: false,
              delay_measured: false, delay_status: 0, delay_frames: 0, rate: 44_100,
              automatic: true, lead_in: 0)
    observation = Timing::PrerollObservation.new(now: now, first_frame_time: first_frame_time,
      has_delay: has_delay, delay_measured: delay_measured, delay_status: delay_status, delay_frames: delay_frames)
    policy = Timing::PrerollPolicy.new(output_rate: rate, automatic_lead_in: automatic, lead_in_ns: lead_in)
    @timing.plan_preroll(start, observation, policy)
  end

  def release?(target, now, time, status = -1, frames = 0)
    @timing.should_release?(target, Timing::ReleaseObservation.new(now: now, target_time: time,
      delay_status: status, delay_frames: frames))
  end

  def test_initial_preroll_and_release_follow_first_frame_time
    first = @timing.start_with_ready_packet(1000)
    assert first.configure_output
    no_time = preroll(first)
    assert_equal 0, no_time.silence_frames
    refute no_time.query_delay
    silence = preroll(first, first_frame_time: 1_150_000_000)
    assert_equal 6615, silence.silence_frames
    assert_equal 4410, silence.maximum_chunk_frames
    target = @timing.release_target_frame(1000, 100)
    assert_equal 900, target.frame
    refute release?(target, 1_000_000_000, 1_150_000_000, 0, -100)
    assert release?(target, 1_150_000_000, 1_150_000_000, 0, -100)
    assert @timing.first_frame?(1000)
    assert_nil @timing.start_with_ready_packet(0xfffffff0)
  end

  def test_primed_delay_and_wrapped_release_respect_exact_boundaries
    first = @timing.start_with_ready_packet(0xfffffff0)
    initial = preroll(first, first_frame_time: 1_200_000_000, has_delay: true, rate: 48_000)
    assert_equal 4800, initial.silence_frames
    refute initial.query_delay
    @timing.mark_silence_submitted(initial)
    assert preroll(first, first_frame_time: 1_200_000_000, has_delay: true, rate: 48_000).query_delay
    unavailable = preroll(first, first_frame_time: 1_200_000_000, has_delay: true, delay_measured: true,
      delay_status: -1, delay_frames: 100, rate: 48_000)
    assert_equal 0, unavailable.silence_frames
    negative_delay = preroll(first, first_frame_time: 1_050_000_000, has_delay: true, delay_measured: true,
      delay_frames: -100, rate: 48_000)
    assert_equal 2500, negative_delay.silence_frames
    target = @timing.release_target_frame(0xfffffff0, 4410)
    assert_equal 0xfffffff0 - 4410, target.frame
    refute release?(target, 1_000_000_000, 1_000_000_001, 0, -100)
    assert release?(target, 1_000_000_001, 1_000_000_001, 0, -100)
    subsequent = @timing.release_target_frame(100, 4410)
    assert release?(subsequent, 1_000_000_000, 2_000_000_000, 0, -100)
    refute release?(subsequent, 1_000_000_000, 2_000_000_000, 0, 4410)
    refute release?(subsequent, 1_000_000_000, 11_000_000_000)
    assert release?(subsequent, 1_000_000_000, 11_000_000_001)
  end

  def test_flush_resync_and_arrivals_invalidate_plans_and_control_output_configuration
    first = @timing.start_with_ready_packet(100)
    action = preroll(first, first_frame_time: 1_050_000_000, has_delay: true, rate: 48_000)
    target = @timing.release_target_frame(100, 4410)
    @timing.on_flush
    refute @timing.may_apply?(action)
    refute release?(target, 20_000_000_000, 1_000_000_000, 0, 0)
    first = @timing.start_with_ready_packet(200)
    unprimed = preroll(first, first_frame_time: 1_050_000_000, has_delay: true, rate: 48_000)
    refute unprimed.query_delay
    assert_equal 2400, unprimed.silence_frames
    @timing.on_resync
    first = @timing.start_with_ready_packet(300)
    assert preroll(first, first_frame_time: 1_050_000_000, has_delay: true, rate: 48_000).query_delay
    @timing.on_arrival(:overflow)
    refute @timing.may_apply?(unprimed)
    first = @timing.start_with_ready_packet(400)
    assert first.configure_output
    assert @timing.first_frame?(400)
    @timing.on_buffer_reset
    first = @timing.start_with_ready_packet(400)
    refute first.configure_output
    @timing.on_arrival(:first)
    first = @timing.start_with_ready_packet(500)
    assert first.configure_output
  end

  def test_concurrent_overflow_arrivals_invalidate_stale_plans_without_stopping_buffering
    arrival = Thread.new { 1000.times { @timing.on_arrival(:overflow) } }
    1000.times do |index|
      start = @timing.start_with_ready_packet(index + 1)
      refute_nil start
      preroll(start, first_frame_time: 1_200_000_000, has_delay: true, rate: 48_000, automatic: false)
    end
    arrival.join
    assert @timing.start_with_ready_packet(600)
  end

  def test_manual_lead_in_boundary_and_preroll_completion_control_release
    @timing.on_resync
    before_reset = @timing.start_with_ready_packet(600)
    assert preroll(before_reset, first_frame_time: 1_100_000_000, has_delay: true, rate: 48_000).query_delay
    @timing.reset_for_play
    first = @timing.start_with_ready_packet(600)
    assert_operator first.revision, :>, before_reset.revision
    assert first.configure_output
    assert_equal 0, preroll(first, first_frame_time: 1_100_000_001, has_delay: true, rate: 48_000,
      automatic: false, lead_in: 100_000_000).silence_frames
    assert_equal 4800, preroll(first, first_frame_time: 1_100_000_000, has_delay: true, rate: 48_000,
      automatic: false, lead_in: 100_000_000).silence_frames
    target = @timing.release_target_frame(600, 0)
    refute release?(target, 1_100_000_000, 1_100_000_000, 0)
    complete = preroll(first, now: 1_100_000_000, first_frame_time: 1_100_000_000, has_delay: true, rate: 48_000)
    assert_equal 0, complete.silence_frames
    assert release?(target, 1_100_000_000, 1_100_000_000, 0)
  end
end
