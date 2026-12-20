require "minitest/autorun"
require "shairport2/transport/buffered_flush_policy"
require "shairport2/transport/buffered_playback_policy"

class BufferedPoliciesTest < Minitest::Test
  Transport = Shairport2::Transport

  def test_immediate_and_deferred_flush_order_and_wraparound
    policy = Transport::BufferedFlushPolicy.new
    assert policy.request_deferred(from_sequence: 10, from_timestamp: 100, until_sequence: 30, until_timestamp: 300)
    assert policy.request_deferred(from_sequence: 20, from_timestamp: 200, until_sequence: 40, until_timestamp: 400)
    assert policy.evaluate(true, 10, 0).discard_current
    policy.request_immediate(until_sequence: 15, until_timestamp: 150)
    overrun = policy.evaluate(true, 16, 999)
    refute overrun.discard_current
    assert_equal %i[immediate_started immediate_overrun immediate_completed deferred_cancelled], overrun.events.map(&:kind)
    assert_equal 20, overrun.events.last.from_sequence
    refute policy.evaluate(true, 20, 0).discard_current

    policy.request_immediate(until_sequence: 0x800001, until_timestamp: 200)
    assert policy.evaluate(true, 0x7fffff, 0).discard_current
    assert policy.evaluate(true, 0, 0).discard_current
    refute policy.evaluate(true, 1, 0).discard_current
  end

  def test_deferred_flush_has_bounded_slots_and_endpoint_is_retained
    policy = Transport::BufferedFlushPolicy.new
    10.times do |index|
      assert policy.request_deferred(from_sequence: 10, from_timestamp: index, until_sequence: 20, until_timestamp: 200)
    end
    refute policy.request_deferred(from_sequence: 10, from_timestamp: 999, until_sequence: 30, until_timestamp: 300)
    start = policy.evaluate(true, 10, 0)
    assert start.discard_current
    assert_equal 20, start.events.size
    assert_equal %i[deferred_activated deferred_discard] * 10, start.events.map(&:kind)
    endpoint = policy.evaluate(true, 20, 999)
    refute endpoint.discard_current
    assert_equal [:deferred_completed] * 10, endpoint.events.map(&:kind)
    assert policy.request_deferred(from_sequence: 20, from_timestamp: 0, until_sequence: 20, until_timestamp: 0)
    refute policy.evaluate(true, 20, 0).discard_current
  end

  def test_playback_admission_timing_and_sequence_wrap
    policy = Transport::BufferedPlaybackPolicy.new(0.25)
    start = policy.on_play_state(true)
    assert start.started
    assert start.need_fresh_block
    assert_equal [:wait_clock, 20_000], policy.admit(nil, 0, 0, 0).then { |value| [value.kind, value.wait_us] }
    boundary = policy.admit(1_350_000_000, 1_000_000_000, 1024, 48_000)
    assert_equal :wait_packet, boundary.kind
    assert_equal 42_666, boundary.wait_us
    assert_equal :prepare, policy.admit(1_349_999_999, 1_000_000_000, 1024, 48_000).kind
    assert_equal :consume_late, policy.admit(999_999_999, 1_000_000_000, 1024, 48_000).kind
    policy.seed_player_sequence(0x7fffff)
    first = policy.plan_authenticated(1000, true, 1024)
    assert first.first
    assert first.mute
    assert_equal 0xffff, first.sequence
    policy.did_submit(1000, 1024)
    next_block = policy.plan_authenticated(1000, true, 1024)
    assert_equal 0, next_block.sequence
    assert_equal(-1024, next_block.gap)
    refute next_block.skip_too_old
    assert policy.plan_authenticated(999, true, 1024).skip_too_old
    assert policy.on_play_state(false).reset_player
    policy.on_play_state(true)
    assert policy.plan_authenticated(3000, true, 1024).first
  end
end
