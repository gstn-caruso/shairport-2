require "minitest/autorun"
require "shairport2/audio/playback_samples"

class PlaybackSamplesTest < Minitest::Test
  Audio = Shairport2::Audio

  def native_audio(values, channels, bits)
    format = bits == 16 ? "s*" : "l*"
    Audio::ConvertedAudio.new(values.pack(format), values.length / channels, 0,
                             Audio::NativePcmShape.new(channels, bits, bits))
  end

  def encode(audio, mode: :stereo, style: :basic, delta: 0, choose: ->(_frames) { 1 })
    samples = Audio::PlaybackSamples.new(choose: choose)
    encoder = Audio::PcmEncoder.new(random: -> { 0 })
    assert samples.prepare(audio, mode)
    encoder.configure(sample_format: :s32_le, channels: audio.shape.channels, effective_input_bits: audio.shape.effective_bits)
    encoder.begin_frame(gain_fixed16: 0x10000, mono: mode == :mono)
    samples.encode(encoder, Audio::Correction.new(style, delta))
  end

  def test_stereo_modes_normalize_16_bit_and_32_bit_samples
    expected = {
      stereo: [[-2_147_483_648, 2_147_418_112], [-3, 2]],
      mono: [[-32_768, -32_768], [-1, -1]],
      reverse_stereo: [[2_147_418_112, -2_147_483_648], [2, -3]],
      left_only: [[-2_147_483_648, -2_147_483_648], [-3, -3]],
      right_only: [[2_147_418_112, 2_147_418_112], [2, 2]]
    }
    expected.each do |mode, (expected16, expected32)|
      assert_equal expected16 * 100, encode(native_audio([-32_768, 32_767] * 100, 2, 16), mode: mode).bytes.unpack("l<*")
      assert_equal expected32 * 100, encode(native_audio([-3, 2] * 100, 2, 32), mode: mode).bytes.unpack("l<*")
    end
  end
  def test_non_stereo_channels_preserve_order_for_every_playback_mode
    [1, 6, 8].each do |channels|
      frame = Array.new(channels) { |index| index - 3 }
      audio = native_audio(frame * 100, channels, 16)
      %i[stereo mono reverse_stereo left_only right_only].each do |mode|
        result = encode(audio, mode: mode)
        assert_equal 100, result.frames
        assert_equal frame.map { |value| value << 16 } * 100, result.bytes.unpack("l<*")
      end
    end
  end

  def test_basic_correction_inserts_or_removes_an_interior_frame
    ramp = Array.new(100) { |frame| [frame * 100, 10_000 + frame * 100] }.flatten
    audio = native_audio(ramp, 2, 32)
    [1, 98].each do |selected|
      choices = 0
      chooser = ->(frames) { assert_equal 100, frames; choices += 1; selected }
      inserted = encode(audio, delta: 3, choose: chooser)
      assert_equal 101, inserted.frames
      samples = inserted.bytes.unpack("l<*")
      mean = selected * 100 - 50
      assert_equal [mean, mean + 10_000], samples.slice(selected * 2, 2)
      assert_equal [9900, 19_900], samples.last(2)
      removed = encode(audio, delta: -3, choose: chooser)
      assert_equal 99, removed.frames
      assert_equal [9900, 19_900], removed.bytes.unpack("l<*").last(2)
      encode(audio, delta: 0, choose: chooser)
      assert_equal 2, choices
    end
  end

  def test_vernier_correction_respects_bounds
    [99, 100].each do |frames|
      audio = native_audio([1000, 1000] * frames, 2, 32)
      [-21, -20, -1, 0, 1, 20, 21].each do |delta|
        result = encode(audio, style: :vernier, delta: delta)
        expected = frames + (frames == 100 && delta.abs <= 20 ? delta : 0)
        assert_equal expected, result.frames
        assert_equal [1000], result.bytes.unpack("l<*").uniq
      end
    end
  end

  def test_vernier_preserves_signed_interpolation_at_integer_boundaries
    samples = [-(1 << 31), -1, 0, 1, (1 << 31) - 1, -0x12345678, 0x12345678, -257]
    [2, 6, 8].each do |channels|
      frames = Array.new(103) do |index|
        Array.new(channels) { |channel| samples[(index + channel * 3) % samples.size] }
      end
      [-20, -1, 1, 20].each do |delta|
        output_frames = frames.size + delta
        one = 1 << 32
        step = one * (frames.size - 1) / (output_frames - 1)
        expected = Array.new(output_frames) do |index|
          position = index * step
          before = [position >> 32, frames.size - 1].min
          after = [before + 1, frames.size - 1].min
          weight = position & (one - 1)
          frames[before].zip(frames[after]).map do |left, right|
            numerator = left * (one - weight) + right * weight
            numerator.negative? ? -(-numerator / one) : numerator / one
          end
        end.flatten
        audio = native_audio(frames.flatten, channels, 32)
        result = encode(audio, style: :vernier, delta: delta)
        assert_equal expected, result.bytes.unpack("l<*"), "#{channels} channels, delta=#{delta}"
      end
    end
  end

  def test_empty_and_incoherent_audio_clear_prepared_samples
    samples = Audio::PlaybackSamples.new(choose: ->(_frames) { 1 })
    encoder = Audio::PcmEncoder.new(random: -> { 0 })
    assert samples.prepare(native_audio([1, 1] * 100, 2, 16), :stereo)
    empty = Audio::ConvertedAudio.new("".b, 0, 0, Audio::NativePcmShape.new(0, 0, 0))
    assert samples.prepare(empty, :stereo)
    assert_empty samples.encode(encoder, Audio::Correction.new(:basic, 1)).bytes
    assert samples.prepare(native_audio([1, 1] * 100, 2, 16), :stereo)
    inconsistent = Audio::ConvertedAudio.new("xyz", 100, 0, Audio::NativePcmShape.new(2, 16, 16))
    refute samples.prepare(inconsistent, :stereo)
    assert_empty samples.encode(encoder, Audio::Correction.new(:basic, 1)).bytes
  end
end
