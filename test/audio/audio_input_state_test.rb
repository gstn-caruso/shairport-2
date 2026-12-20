require "minitest/autorun"
require "shairport2/audio/audio_input_state"
require "shairport2/audio/audio_format"

class AudioInputStateTest < Minitest::Test
  Audio = Shairport2::Audio

  def test_packet_shape_and_decoded_format_validity
    input = Audio::AudioInputState.new
    assert_equal [0, 0, false], [input.sample_rate, input.frames_per_packet, input.decoded_format_valid?]
    input.record_packet_shape(Audio::AudioFormat.from_ssrc(0x0000face))
    assert_equal [44_100, 352, false], [input.sample_rate, input.frames_per_packet, input.decoded_format_valid?]
    input.record_decoded_format(Audio::AudioFormat.from_ssrc(0x17000000))
    assert_equal [48_000, 1024, true], [input.sample_rate, input.frames_per_packet, input.decoded_format_valid?]
    input.set_setup_sample_rate(44_100)
    assert_equal [44_100, 1024, true], [input.sample_rate, input.frames_per_packet, input.decoded_format_valid?]
    input.set_setup_packet_frames(512)
    assert_equal [44_100, 512, true], [input.sample_rate, input.frames_per_packet, input.decoded_format_valid?]
    input.begin_playback
    assert_equal [44_100, 352, true], [input.sample_rate, input.frames_per_packet, input.decoded_format_valid?]
  end
end
