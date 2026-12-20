require "minitest/autorun"
require "shairport2/audio/pcm_encoder"

class PcmEncoderTest < Minitest::Test
  PcmEncoder = Shairport2::Audio::PcmEncoder

  def test_wire_formats_and_silence
    encoder = PcmEncoder.new(random: -> { 0 })
    formats = {
      s8: "12ed", u8: "926d", s16_le: "3412cbed", s16_be: "1234edcb",
      s24_3le: "563412a9cbed", s24_3be: "123456edcba9",
      s24_le: "56341200a9cbed00", s24_be: "0012345600edcba9",
      s32_le: "7856341288a9cbed", s32_be: "12345678edcba988"
    }
    formats.each do |format, expected|
      assert encoder.configure(sample_format: format, channels: 2, effective_input_bits: 0)
      encoder.begin_frame(gain_fixed16: 0x10000, mono: false)
      encoder.append_sample(0x12345678)
      encoder.append_sample(-0x12345678)
      audio = encoder.finish_frame
      assert_equal 1, audio.frames
      assert_equal expected, audio.bytes.unpack1("H*")
      silence = encoder.silence(1)
      assert_equal audio.bytes.bytesize, silence.bytes.bytesize
      assert_equal [format == :u8 ? 128 : 0], silence.bytes.bytes.uniq
    end
  end
  def test_native_signed_formats_and_fixed_gain
    encoder = PcmEncoder.new(random: -> { 0 })
    { s16: [-0x1235, "s"], s24: [-0x123457, "l"], s32: [-0x12345678, "l"] }.each do |format, (expected, pack)|
      encoder.configure(sample_format: format, channels: 1, effective_input_bits: 0)
      encoder.begin_frame(gain_fixed16: 0x10000, mono: false)
      encoder.append_sample(-0x12345678)
      assert_equal expected, encoder.finish_frame.bytes.unpack1(pack)
    end
    encoder.configure(sample_format: :s16_le, channels: 1, effective_input_bits: 16)
    encoder.begin_frame(gain_fixed16: 0x8000, mono: false)
    assert encoder.dithers?
    encoder.append_sample(0x12345678)
    assert_equal "1a09", encoder.finish_frame.bytes.unpack1("H*")
  end

  def test_dither_clipping_and_seed_continuity
    calls = 0
    encoder = PcmEncoder.new(random: -> { (calls += 1).odd? ? (1 << 48) - 1 : 0 })
    encoder.configure(sample_format: :s16_le, channels: 1, effective_input_bits: 32)
    encoder.begin_frame(gain_fixed16: 0x10000, mono: false)
    assert encoder.dithers?
    encoder.append_sample((1 << 31) - 1)
    encoder.append_sample(-(1 << 31))
    assert_equal "ff7f0080", encoder.finish_frame.bytes.unpack1("H*")
    assert_equal "0000", encoder.silence(1).bytes.unpack1("H*")
    encoder.begin_frame(gain_fixed16: 0x10000, mono: false)
    encoder.append_sample(0)
    assert_equal "ffff", encoder.finish_frame.bytes.unpack1("H*")
    assert_equal 4, calls
    encoder.configure(sample_format: :s16_le, channels: 1, effective_input_bits: 16)
    encoder.begin_frame(gain_fixed16: 0x10000, mono: false)
    refute encoder.dithers?
    encoder.append_sample(0)
    assert_equal 4, calls
    encoder.finish_frame
    encoder.silence(1, policy: :disabled)
    assert_equal 5, calls
    encoder.begin_frame(gain_fixed16: 0x10000, mono: true)
    assert encoder.dithers?
  end

  def test_invalid_configuration_and_partial_frame
    encoder = PcmEncoder.new(random: -> { 0 })
    refute encoder.configure(sample_format: :auto, channels: 1, effective_input_bits: 16)
    assert encoder.configure(sample_format: :s16, channels: 2, effective_input_bits: 16)
    refute encoder.configure(sample_format: :s16, channels: 0, effective_input_bits: 16)
    encoder.begin_frame(gain_fixed16: 0x10000, mono: false)
    encoder.append_sample(0)
    assert_equal :incomplete_pcm_frame,
                 assert_raises(Shairport2::Audio::AudioError) { encoder.finish_frame }.kind
  end
end
