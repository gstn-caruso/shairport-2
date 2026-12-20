require "minitest/autorun"
require_relative "ffmpeg_test_support"
ENV["SHAIRPORT2_FFMPEG_ACCESSORS"] ||= FFmpegTestSupport.compile_accessors
require "shairport2/audio/audio_decoder"

class AudioDecoderTest < Minitest::Test
  AudioDecoder = Shairport2::Audio::AudioDecoder
  AudioFormat = Shairport2::Audio::AudioFormat

  def test_alac_roundtrip_preserves_distinct_channels_after_decoder_reset
    channels = [
      Array.new(352) { |frame| (frame % 11 - 5) * 3000 },
      Array.new(352) { |frame| -12_000 + frame * 60 }
    ]
    packet = FFmpegTestSupport.alac_packet(sample_rate: 44_100, channels: channels)
    decoder = AudioDecoder.new
    assert_equal :changed, decoder.prepare(AudioFormat.from_ssrc(0x0000face))
    frame = decoder.decode(packet)
    decoder.reset

    assert_nil decoder.current_format
    assert_equal 352, frame.frames
    assert_equal 44_100, frame.sample_rate
    assert_equal 2, frame.channels
    assert_equal :s16p, frame.sample_format
    assert_equal channels, frame.planes.map { |plane| plane.unpack("s<*") }
  ensure
    decoder&.reset
  end
  def test_24_bit_alac_roundtrip
    channels = [
      Array.new(352) { |frame| ((frame - 150) * 1000) << 8 },
      Array.new(352) { |frame| (frame % 13 - 6) << 22 }
    ]
    packet = FFmpegTestSupport.alac_packet(sample_rate: 48_000, channels: channels, sample_bits: 24)
    decoder = AudioDecoder.new
    decoder.prepare(AudioFormat.from_ssrc(0x15000000))
    frame = decoder.decode(packet)

    assert_equal :s32p, frame.sample_format
    assert_equal channels, frame.planes.map { |plane| plane.unpack("l<*") }
  ensure
    decoder&.reset
  end

  def test_aac_decodes_adts_packets_at_each_supported_layout
    decoder = AudioDecoder.new
    [0x16000000, 0x17000000, 0x27000000, 0x28000000].each do |ssrc|
      format = AudioFormat.from_ssrc(ssrc)
      stream = FFmpegTestSupport.aac_stream(sample_rate: format.sample_rate, channels: format.channels)
      expected = FFmpegTestSupport.command("ffmpeg", "-v", "error", "-f", "aac", "-i", "pipe:0",
                                          "-f", "f32le", "pipe:1", input: stream)
      assert_equal :changed, decoder.prepare(format)
      assert_equal :unchanged, decoder.prepare(format)
      frames = FFmpegTestSupport.adts_packets(stream).map { |packet| decoder.decode(packet) }
      frames.each do |frame|
        assert_equal 1024, frame.frames
        assert_equal format.sample_rate, frame.sample_rate
        assert_equal format.channels, frame.channels
        assert_equal :fltp, frame.sample_format
      end
      interleaved = frames.map do |frame|
        channels = frame.planes.map { |plane| plane.unpack("e*") }
        channels.transpose.flatten.pack("e*")
      end.join
      assert_equal expected, interleaved
    end
  ensure
    decoder&.reset
  end

  def test_short_and_unprepared_packets
    decoder = AudioDecoder.new
    assert_equal :packet_too_short, assert_raises(Shairport2::Audio::AudioError) { decoder.decode("a" * 8) }.kind
    assert_equal :not_prepared, assert_raises(Shairport2::Audio::AudioError) { decoder.decode("a" * 16) }.kind
  ensure
    decoder&.reset
  end

  def test_malformed_packet_preserves_format
    decoder = AudioDecoder.new
    format = AudioFormat.from_ssrc(0x0000face)
    decoder.prepare(format)
    error = assert_raises(Shairport2::Audio::AudioError) { decoder.decode("\0" * 16) }
    assert_includes [:send_failed, :receive_failed], error.kind
    assert_equal format, decoder.current_format
    decoder.reset
    decoder.reset
    assert_nil decoder.current_format
  ensure
    decoder&.reset
  end
end
