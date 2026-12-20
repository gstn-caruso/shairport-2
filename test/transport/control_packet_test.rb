require "minitest/autorun"
require "shairport2/transport/control_packet"

class ControlPacketTest < Minitest::Test
  Transport = Shairport2::Transport

  def live(**overrides)
    Transport::ControlLiveSettings.new(**{
      realtime: true, input_rate: 44_100, backend_buffer_seconds: 0.1,
      shared_offset_seconds: 0, warning_issued: false, drop_fraction: 0
    }.merge(overrides))
  end

  def anchor(first: 100_000, second: 177_175, sentinel: true, type: 0xd7)
    [sentinel ? 0x10 : 0, type, 0, 0, first, 0x0102030405060708, second, 0x1122334455667788].pack("C4NQ>NQ>")
  end

  def test_control_latency_checks_wraparound_and_bounds
    normal = Transport::ControlLatency.calculate(100_000, 177_175, 44_100, 0.10001, 0.01, false)
    assert_equal [77_175, 83_790, 84_231, false], normal.to_h.values
    warned = Transport::ControlLatency.calculate(100_000, 177_175, 44_100, 0.1, -10, false)
    assert_equal [77_175, 83_790, 83_790, true], warned.to_h.values
    assert_equal(-357_210, Transport::ControlLatency.calculate(100_000, 177_175, 44_100, 0.1, -10, true).total)
    assert_nil Transport::ControlLatency.calculate(0, 0x7fffffff, 44_100, 0, 0, false)
    [Float::INFINITY, -Float::INFINITY, Float::NAN, 1e100, -1e100].each do |value|
      assert_nil Transport::ControlLatency.calculate(100_000, 177_175, 44_100, value, 0, false)
      assert_nil Transport::ControlLatency.calculate(100_000, 177_175, 44_100, 0, value, false)
    end
    assert_equal 88_200, Transport::ControlLatency.calculate(0xfffffff0, 77_159, 44_100, 0, 0, false).total
    assert_equal 0x7fffffff, Transport::ControlLatency.calculate(0, 0xffffd4ef, 1, 0, 2_147_483_647.9, true).total
    assert_equal 88_200, Transport::ControlLatency.calculate(100_000, 177_175, 0, 0.1, -10, false).total
  end

  def test_admitted_anchor_orders_effects_and_copies_fields
    coordinator = Transport::ControlPacketCoordinator.new(start_ns: 0)
    bytes = anchor
    decision = coordinator.handle(bytes, settings: live, now_ns: 0)
    assert_equal %i[initialized first_sentinel capture_peer_if_absent set_latency set_anchor], decision.map(&:kind)
    bytes.clear
    assert_equal 83_790, decision[3].details[:latency]
    assert_equal({ anchor_frame: 88_975, clock_id: 0x1122334455667788, time_ns: 0x0102030405060708 }, decision[4].details)
  end

  def test_stale_boundary_and_realtime_timeout
    coordinator = Transport::ControlPacketCoordinator.new(start_ns: 1_000_000_000)
    packet = anchor(type: 0xd6, sentinel: false)
    assert_equal %i[initialized stale], coordinator.handle(packet, settings: live, now_ns: 1_001_999_999).map(&:kind)
    decision = coordinator.handle(packet, settings: live, now_ns: 1_002_000_000)
    assert_equal %i[first_sentinel capture_peer_if_absent retransmit], decision.map(&:kind)
    assert_equal packet.byteslice(6..), decision.last.details[:bytes]
    assert_empty coordinator.handle("", settings: live(realtime: false), now_ns: 1_002_000_001, error_code: Errno::EAGAIN::Errno)
    assert_equal [:reset_anchor], coordinator.handle("", settings: live, now_ns: 1_002_000_001, error_code: Errno::EAGAIN::Errno).map(&:kind)
    assert_equal :first_sentinel, coordinator.handle(packet, settings: live, now_ns: 1_002_000_001).first.kind
  end
end
