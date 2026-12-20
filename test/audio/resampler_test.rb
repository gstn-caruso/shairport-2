require "minitest/autorun"
require_relative "ffmpeg_test_support"
ENV["SHAIRPORT2_FFMPEG_ACCESSORS"] ||= FFmpegTestSupport.compile_accessors
require "shairport2/audio/resampler"

class ResamplerTest < Minitest::Test
  AudioFormat = Shairport2::Audio::AudioFormat
  Resampler = Shairport2::Audio::Resampler
  OutputFormat = Shairport2::Audio::OutputFormat
  DecodedAudioFrame = Shairport2::Audio::DecodedAudioFrame

  def test_same_rate_preserves_stereo_samples
    format = AudioFormat.from_ssrc(0x0000face)
    resampler = Resampler.new
    output = OutputFormat.new(rate: 44_100, channels: 2)
    assert_equal :changed, resampler.configure(format, :s16p, output)
    frame = DecodedAudioFrame.new(4, 44_100, 2, :s16p,
                                  [[5, -5, 10, -10].pack("s*"), [9, -9, 20, -20].pack("s*")])
    converted = resampler.convert(frame)
    assert_equal [5, 9, -5, -9, 10, 20, -10, -20], converted.bytes.unpack("s*")
    assert_equal 4, converted.frames
    assert_equal 0, converted.retained_frames
    assert_equal [2, 16, 16], [converted.shape.channels, converted.shape.sample_bits,
                               converted.shape.effective_bits]
    assert_equal :unchanged, resampler.configure(format, :s16p, output)
  ensure
    resampler&.reset
  end
  def test_mapping_applies_before_pcm_output
    format = AudioFormat.from_ssrc(0x0000face)
    resampler = Resampler.new
    output = OutputFormat.new(rate: 44_100, channels: 4, mapping_enabled: true,
                              channel_names: %w[FR FM -- FL])
    resampler.configure(format, :s16p, output)
    frame = DecodedAudioFrame.new(1, 44_100, 2, :s16p,
                                  [[-5].pack("s*"), [9].pack("s*")])
    converted = resampler.convert(frame)
    assert_equal [9, 2, 0, -5], converted.bytes.unpack("s*")
    assert_equal 4, converted.shape.channels
  ensure
    resampler&.reset
  end
  def test_resampling_shapes_and_retention_for_all_supported_formats
    resampler = Resampler.new
    [0x0000face, 0x15000000, 0x16000000, 0x17000000, 0x27000000, 0x28000000].each do |ssrc|
      format = AudioFormat.from_ssrc(ssrc)
      if format.aac?
        decoded, pack, value, first = :fltp, "f*", 0.0625, 0x08000000
      elsif format.sample_bits == 16
        decoded, pack, value, first = :s16p, "s*", 512, 512
      else
        decoded, pack, value, first = :s32p, "l*", 0x01000000, 0x01000000
      end
      planes = Array.new(format.channels) { |channel| Array.new(256, value * (channel + 1)).pack(pack) }
      frame = DecodedAudioFrame.new(256, format.sample_rate, format.channels, decoded, planes)
      [format.sample_rate, format.sample_rate == 44_100 ? 48_000 : 44_100].each do |rate|
        output = OutputFormat.new(rate: rate, channels: format.channels)
        assert_equal :changed, resampler.configure(format, decoded, output)
        converted = resampler.convert(frame)
        bits = format.sample_bits == 16 ? 16 : 32
        assert_equal [format.channels, bits, format.aac? ? 32 : format.sample_bits],
                     [converted.shape.channels, converted.shape.sample_bits, converted.shape.effective_bits]
        assert_equal converted.frames * converted.shape.bytes_per_frame, converted.bytes.bytesize
        assert_operator converted.frames, :>, 0
        if rate == format.sample_rate
          assert_equal 256, converted.frames
          assert_equal 0, converted.retained_frames
          assert_equal first, converted.bytes.unpack1(bits == 16 ? "s" : "l")
        else
          assert_operator converted.retained_frames, :>, 0
          assert_equal :unchanged, resampler.configure(format, decoded, output)
          assert_equal converted.retained_frames, resampler.retained_frames
          assert_operator resampler.flush, :>, 0
          assert_equal 0, resampler.retained_frames
        end
      end
    end
  ensure
    resampler&.reset
  end

  def test_mono_mixdown_and_stereo_reconfiguration
    format = AudioFormat.from_ssrc(0x0000face)
    resampler = Resampler.new
    resampler.configure(format, :s16p, OutputFormat.new(rate: 44_100, channels: 1, mixdown: true))
    frame = DecodedAudioFrame.new(2, 44_100, 2, :s16p, [[8, 9].pack("s*"), [10, 11].pack("s*")])
    mono = resampler.convert(frame)
    assert_equal 4, mono.bytes.bytesize
    assert_equal :changed, resampler.configure(format, :s16p, OutputFormat.new(rate: 44_100, channels: 2))

    silence = resampler.silence(64)
    assert_equal 64, silence.frames
    assert_equal 0, silence.retained_frames
    assert_equal "\0" * 256, silence.bytes
  ensure
    resampler&.reset
  end

  def test_invalid_configuration_does_not_replace_context
    format = AudioFormat.from_ssrc(0x0000face)
    resampler = Resampler.new
    assert_equal 0, resampler.flush
    assert_equal :not_configured, assert_raises(Shairport2::Audio::AudioError) { resampler.silence(64) }.kind
    resampler.configure(format, :s16p, OutputFormat.new(rate: 44_100, channels: 2))
    error = assert_raises(Shairport2::Audio::AudioError) do
      resampler.configure(format, :s16p, OutputFormat.new(rate: 0, channels: 2))
    end
    assert_equal :invalid_format, error.kind
    assert resampler.configured_for?(format)
    invalid = DecodedAudioFrame.new(2, 44_100, 2, :s32p, [])
    assert_equal :invalid_frame, assert_raises(Shairport2::Audio::AudioError) { resampler.convert(invalid) }.kind
    resampler.reset
    resampler.reset
    refute resampler.configured_for?(format)
  ensure
    resampler&.reset
  end
end
