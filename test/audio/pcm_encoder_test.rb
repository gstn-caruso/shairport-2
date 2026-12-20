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

  def test_batch_encoding_preserves_signed_saturation_dither_and_byte_order
    samples = [-(1 << 32), -(1 << 31), -0x12345678, -65537, -1, 0, 1,
               65537, 0x12345678, (1 << 31) - 1, 1 << 32, 0]
    settings = [[0x10000, false, 0], [0x10000, false, 32], [0x8000, false, 32],
                [0x18000, false, 16], [-0x10000, false, 32], [(1 << 31) - 1, false, 32],
                [0x10000, true, 16]]
    PcmEncoder::ENCODINGS.each do |format, encoding|
      settings.each do |gain, mono, input_bits|
        random = Random.new(123)
        reference_random = Random.new(123)
        encoder = PcmEncoder.new(random: -> { random.rand(1 << 64) })
        encoder.configure(sample_format: format, channels: 2, effective_input_bits: input_bits)
        encoder.begin_frame(gain_fixed16: gain, mono: mono)
        dither = gain != 0x10000 || mono || input_bits > encoding.bits
        expected, = reference_encode(samples, encoding, gain, dither, reference_random, 0)

        encoder.append_sample(samples.first)
        encoder.append_samples(samples.drop(1))
        result = encoder.finish_frame
        assert_equal samples.size / 2, result.frames
        assert_equal expected, result.bytes, "#{format}, gain=#{gain}, mono=#{mono}, effective bits=#{input_bits}"
      end
    end
  end

  def test_silence_advances_the_full_random_source_across_output_format_changes
    random = Random.new(456)
    reference_random = Random.new(456)
    encoder = PcmEncoder.new(random: -> { random.rand(1 << 64) })
    encoder.configure(sample_format: :s32_le, channels: 2, effective_input_bits: 32)
    encoder.begin_frame(gain_fixed16: 0x10000, mono: false)
    expected, previous_random = reference_encode(Array.new(34, 0), PcmEncoder::ENCODINGS.fetch(:s32_le),
                                                   0x10000, false, reference_random, 0, silence: true)
    assert_equal expected, encoder.silence(17, policy: :disabled).bytes

    encoder.configure(sample_format: :s8, channels: 2, effective_input_bits: 32)
    encoder.begin_frame(gain_fixed16: 0x10000, mono: false)
    expected, previous_random = reference_encode(Array.new(6, 0), PcmEncoder::ENCODINGS.fetch(:s8),
                                                   0x10000, true, reference_random, previous_random, silence: true)
    assert_equal expected, encoder.silence(3).bytes

    samples = [-1, 1, -65536, 65536]
    expected, = reference_encode(samples, PcmEncoder::ENCODINGS.fetch(:s8), 0x10000,
                                 true, reference_random, previous_random)
    encoder.begin_frame(gain_fixed16: 0x10000, mono: false)
    encoder.append_samples(samples)
    assert_equal expected, encoder.finish_frame.bytes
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

  private

  # The reference's signed 64-bit saturation and triangular dither before
  # quantization. Keep the full-precision arithmetic independent of the fast path.
  def reference_encode(samples, encoding, gain, dither, random, previous_random, silence: false)
    minimum = -(1 << 63)
    maximum = (1 << 63) - 1
    shift = 64 - encoding.bits
    mask = (1 << shift) - 1
    bytes = +"".b
    samples.each do |sample|
      scaled = (sample * gain * 65536).clamp(minimum, maximum)
      if dither || silence
        value = random.rand(1 << 64)
        noise = (value & mask) - (previous_random & mask)
        previous_random = value
        scaled = (scaled + noise).clamp(minimum, maximum) if dither
      end
      quantized = (scaled >> shift) + encoding.bias
      quantized &= (1 << encoding.bits) - 1 unless encoding.sign_extend
      encoding.bytes.times do |byte|
        offset = encoding.little_endian ? byte : encoding.bytes - byte - 1
        bytes << ((quantized >> (offset * 8)) & 0xff)
      end
    end
    [bytes, previous_random]
  end
end
