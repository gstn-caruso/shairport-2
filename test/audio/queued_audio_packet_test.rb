require "minitest/autorun"
require "shairport2/audio/queued_audio_packet"

class QueuedAudioPacketTest < Minitest::Test
  Audio = Shairport2::Audio

  class FrameCapture
    attr_reader :frame, :silenced

    def convert(frame)
      @frame = frame
      Audio::ConvertedAudio.new(frame.planes.join, frame.frames, 0, Audio::NativePcmShape.new(frame.channels, 16, 16))
    end

    def silence(frames)
      @silenced = frames
      Audio::ConvertedAudio.new("\0" * (frames * 4), frames, 0, Audio::NativePcmShape.new(2, 16, 16))
    end
  end

  def test_trim_accumulates_across_timestamp_wrap_and_converts_remaining_planes
    format = Audio::AudioFormat.from_ssrc(0x0000face)
    frame = Audio::DecodedAudioFrame.new(5, 44_100, 2, :s16p,
                                        [[1, 2, 3, 4, 5].pack("s*"), [6, 7, 8, 9, 10].pack("s*")])
    packet = Audio::QueuedAudioPacket.new(format: format, sequence: 9, timestamp: 0xfffffffe,
                                         timestamp_gap: -5, frame: frame)
    assert packet.trim_before(0xffffffff)
    assert packet.trim_before(1)
    assert_equal 1, packet.metadata.timestamp
    assert_equal 2, packet.metadata.frames
    refute packet.trim_before(3)
    assert_equal 5, packet.samples_decoded
    conversion = FrameCapture.new
    packet.convert_with(conversion)
    assert_equal [[4, 5], [9, 10]], conversion.frame.planes.map { |plane| plane.unpack("s*") }
  end

  def test_missing_decode_mutes_to_packet_shape
    format = Audio::AudioFormat.from_ssrc(0x17000000)
    packet = Audio::QueuedAudioPacket.new(format: format, sequence: 10, timestamp: 120,
                                         timestamp_gap: 0, frame: nil)
    assert_equal :fltp, packet.sample_format_for_conversion
    assert_equal 0, packet.samples_decoded
    packet.mute
    assert_equal 1024, packet.metadata.frames
    conversion = FrameCapture.new
    packet.convert_with(conversion)
    assert_equal 1024, conversion.silenced
  end
end
