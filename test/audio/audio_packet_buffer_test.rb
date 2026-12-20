require "minitest/autorun"
require "shairport2/audio/audio_packet_buffer"

class AudioPacketBufferTest < Minitest::Test
  Audio = Shairport2::Audio

  def packet(sequence, timestamp = 1000)
    format = Audio::AudioFormat.from_ssrc(0x0000face)
    frame = Audio::DecodedAudioFrame.new(16, 44_100, 2, :s16p, ["\0" * 32, "\0" * 32])
    Audio::QueuedAudioPacket.new(format: format, sequence: sequence, timestamp: timestamp, timestamp_gap: 0, frame: frame)
  end

  def test_wraparound_gap_late_duplicate_and_overflow
    buffer = Audio::AudioPacketBuffer.new
    assert_nil buffer.front
    assert_equal :first, buffer.accept(65535, now: 100) { packet(65535) }.kind
    assert_equal :ahead, buffer.accept(1, now: 110) { packet(1) }.kind
    assert_equal 3, buffer.occupancy
    first = buffer.front
    assert_equal :late, buffer.accept(0, now: 120) { packet(0) }.kind
    assert_nil buffer.take_front_if(first.revision)
    assert_equal :duplicate, buffer.accept(0, now: 130) { flunk "duplicate decode" }.kind
    [65535, 0, 1].each do |sequence|
      front = buffer.front
      assert_equal sequence, front.packet.sequence
      assert_equal sequence, buffer.take_front_if(front.revision).metadata.sequence
    end
    assert_equal :too_late, buffer.accept(65535, now: 140) { flunk "late decode" }.kind
    assert_equal :overflow, buffer.accept(2000, now: 150) { packet(2000) }.kind
    assert_equal 1, buffer.occupancy
    assert_equal 2000, buffer.front.packet.sequence
  end

  def test_factory_failure_preserves_admission_window_and_revision
    buffer = Audio::AudioPacketBuffer.new
    revision = buffer.revision
    observed = []
    assert_raises(RuntimeError) { buffer.accept(70, now: 0, observe: observed.method(:<<)) { raise "decode failed" } }
    assert_equal revision, buffer.revision
    assert_nil buffer.front
    assert_empty observed
    first = buffer.accept(71, now: 1, observe: observed.method(:<<)) { packet(71) }
    assert_equal :first, first.kind
    assert_equal [:first], observed
    assert_raises(RuntimeError) { buffer.accept(2000, now: 2, observe: observed.method(:<<)) { raise "decode failed" } }
    assert_equal first.revision, buffer.revision
    assert_equal [:first], observed
    assert_equal 1, buffer.occupancy
    assert_equal 71, buffer.front.packet.sequence
  end
  def test_missing_packet_snapshot_and_extraction
    buffer = Audio::AudioPacketBuffer.new
    buffer.accept(65535, now: 200) { packet(65535, 2000) }
    buffer.accept(1, now: 300) { packet(1, 2032) }
    first = buffer.front
    saved_packet = buffer.take_front_if(first.revision)
    assert_equal 65535, saved_packet.metadata.sequence
    missing = buffer.front
    assert_equal Audio::AudioPacketMetadata.new(0, 0, 0, 0, 0, false), missing.packet
    assert_nil missing.sample_format
    assert_nil buffer.take_front_if(first.revision)
    assert_equal Audio::MissingAudioPacket.new(0), buffer.take_front_if(missing.revision)
    assert_equal 1, buffer.front.packet.sequence
    buffer.reset
    assert_equal 16, saved_packet.samples_decoded
    assert_nil buffer.front
  end

  def test_flush_history_and_boundaries
    buffer = Audio::AudioPacketBuffer.new
    buffer.accept(30, now: 1000) { packet(30, 8000) }
    buffer.accept(31, now: 1001) { packet(31, 8016) }
    old = buffer.front
    flush_id = buffer.request_flush(8005)
    assert_equal Audio::AudioPacketBuffer::FlushEffect.new(flush_id, true, false, true, 0), buffer.apply_flush
    assert_nil buffer.take_front_if(old.revision)
    assert_equal 8005, buffer.front.packet.timestamp
    assert_equal 11, buffer.front.packet.frames
    refute buffer.apply_flush.flush_output
    future_id = buffer.request_flush(9000)
    assert_equal Audio::AudioPacketBuffer::FlushEffect.new(future_id, true, true, false, 2), buffer.apply_flush
    assert_equal 0, buffer.occupancy
    buffer.accept(40, now: 1100) { packet(40, 9005) }
    assert_equal Audio::AudioPacketBuffer::FlushEffect.new(future_id, false, false, true, 0), buffer.apply_flush
    assert_equal 0, buffer.discard_packets_starting_before(9005)
    buffer.request_flush(0)
    effect = buffer.apply_flush
    assert effect.flush_output
    assert effect.complete
    assert effect.reset_timing
    assert_equal 0, buffer.occupancy
    buffer.accept(50, now: 1200) { packet(50, 10_000) }
    boundary_id = buffer.request_flush(10_016)
    assert_equal Audio::AudioPacketBuffer::FlushEffect.new(boundary_id, true, true, true, 1), buffer.apply_flush
    refute buffer.apply_flush.flush_output
  end

  def test_flush_waits_for_missing_audio
    buffer = Audio::AudioPacketBuffer.new
    buffer.accept(30, now: 1000) { packet(30, 8000) }
    buffer.accept(32, now: 1001) { packet(32, 8032) }
    flush_id = buffer.request_flush(8026)
    assert_equal Audio::AudioPacketBuffer::FlushEffect.new(flush_id, true, false, false, 1), buffer.apply_flush
    assert_equal 31, buffer.front.packet.sequence
    refute buffer.front.packet.ready
    buffer.accept(31, now: 1100) { packet(31, 8016) }
    assert_equal Audio::AudioPacketBuffer::FlushEffect.new(flush_id, false, false, true, 0), buffer.apply_flush
    assert_equal 8026, buffer.front.packet.timestamp
    assert_equal 6, buffer.front.packet.frames
  end

  def test_wait_observes_signals_and_releases_lock
    buffer = Audio::AudioPacketBuffer.new
    before = buffer.revision
    buffer.reset
    assert buffer.wait_for_change(before, deadline_monotonic: 0)
    refute buffer.wait_for_change(buffer.revision, deadline_monotonic: 0)
    revision = buffer.revision
    thread = Thread.new do
      buffer.wait_for_change(revision, deadline_monotonic: Process.clock_gettime(Process::CLOCK_MONOTONIC) + 1)
    end
    buffer.accept(30, now: 1000) { packet(30) }
    assert thread.value
  ensure
    thread&.join
  end

  def test_missing_audio_retransmissions_resolve_when_late_packet_arrives
    buffer = Audio::AudioPacketBuffer.new
    policy = Audio::RetryPolicy.new(first_check_after: 5, repeat_after: 10, playback_latency: 100)
    buffer.accept(65535, now: 100, policy: policy) { packet(65535) }
    admission = buffer.accept(2, now: 110, policy: policy) { packet(2) }
    assert_empty admission.resend_ranges
    assert_equal [Audio::ResendRange.new(0, 2)], buffer.due(115, policy)
    buffer.accept(0, now: 116, policy: policy) { packet(0) }
    assert_equal [Audio::ResendRange.new(1, 1)], buffer.due(125, policy)
  end
end
