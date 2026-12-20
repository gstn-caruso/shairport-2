require "minitest/autorun"
require "shairport2/audio/audio_format"

class AudioFormatTest < Minitest::Test
  AudioFormat = Shairport2::Audio::AudioFormat

  def test_supported_formats
    expected = [
      [0x0000face, :alac, 44_100, 2, 352, 16, :s16, 2, "ALAC/44100/S16_LE/2"],
      [0x15000000, :alac, 48_000, 2, 352, 24, :s24, 2, "ALAC/48000/S24_LE/2"],
      [0x16000000, :aac, 44_100, 2, 1024, 24, :s32, 2, "AAC/44100/F24/2"],
      [0x17000000, :aac, 48_000, 2, 1024, 24, :s32, 2, "AAC/48000/F24/2"],
      [0x27000000, :aac, 48_000, 6, 1024, 24, :s32, 6, "AAC/48000/F24/5.1"],
      [0x28000000, :aac, 48_000, 8, 1024, 24, :s32, 7, "AAC/48000/F24/7.1"]
    ]
    expected.each do |ssrc, *values|
      format = AudioFormat.from_ssrc(ssrc)
      assert_equal values, [format.codec, format.sample_rate, format.channels,
                            format.frames_per_packet, format.sample_bits,
                            format.suggested_sample_format, format.aac_channel_configuration,
                            format.name]
    end
  end

  def test_unknown_formats
    assert_nil AudioFormat.from_ssrc(0)
    assert_nil AudioFormat.from_ssrc(0xf00d)
  end
end
