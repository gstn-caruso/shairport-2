require "minitest/autorun"
require "shairport2/transport/buffered_diagnostics"
require "shairport2/transport/buffered_playback_policy"

class BufferedDiagnosticsTest < Minitest::Test
  Transport = Shairport2::Transport
  Packet = Data.define(:sequence, :timestamp, :ssrc)

  def setup
    @messages = []
    @reporter = Transport::BufferedDiagnostics.new(connection_id: 7, desired_buffer_seconds: 2.0,
      diagnostic: ->(kind, detail) { @messages << [kind, detail] })
    @format = Shairport2::Audio::AudioFormat.from_ssrc(0x17000000)
  end

  def test_format_history_with_wraparound_and_discontinuities
    first = Packet.new(0x7fffff, 0xfffffc00, @format.ssrc)
    @reporter.packet(first, @format, initial: true, length: 100)
    assert_equal [[:buffered_debug, [2, 'Connection 7: incoming audio encoding is "AAC/48000/F24/2".']],
                  [:buffered_debug, [2, "Preparing initial decoding chain for AAC/48000/F24/2."]]], @messages
    @messages.clear
    @reporter.packet(Packet.new(0, 0, @format.ssrc), @format, initial: false, length: 100)
    assert_empty @messages
    @reporter.packet(Packet.new(2, 1030, @format.ssrc), @format, initial: false, length: 100)
    assert_includes @messages, [:buffered_debug, [2, "reading block 2, the sequence number differs from the expected sequence number 1. The previous sequence number was 0"]]
    assert_includes @messages, [:buffered_debug, [2, "reading block 2, the timestamp 1030 differs from expected_timestamp 1024."]]
    @messages.clear
    changed = Shairport2::Audio::AudioFormat.from_ssrc(0x28000000)
    @reporter.packet(Packet.new(3, 2054, changed.ssrc), changed, initial: false, length: 100)
    assert_equal [[:buffered_debug, [2, 'Connection 7: incoming audio encoding is switching to "AAC/48000/F24/7.1".']]], @messages
  end

  def test_admission_and_submission_diagnostics_use_reference_values
    block = Packet.new(123, 1000, @format.ssrc)
    @reporter.admission(block, Transport::BufferedAdmission.new(:wait_packet, true, 10, 3_000_000_000))
    assert_includes @messages, [:buffered_debug, [1, "incoming frame, sequence number 123 suddenly has a lead time of 3.000000 seconds, with a desired decoded buffer length of 2.000000."]]
    @reporter.admission(block, Transport::BufferedAdmission.new(:consume_late, false, 0, -1_000_000_000))
    assert_includes @messages, [:buffered_debug, [3, "skipped deciphering block 123 with timestamp 1000 because its lead time is out of range at -1.000000 seconds."]]
    plan = Transport::BufferedSubmissionPlan.new(true, true, false, 123, 0, 1000, 0)
    @reporter.submission(block, @format, plan, 48000)
    assert_includes @messages, [:buffered_debug, [2, "Connection 7: muting first AAC block -- block 123 -- timestamp 1000."]]
    assert_includes @messages, [:buffered_debug, [2, "Connection 7: first block 123, first timestamp 1000."]]
  end
end
