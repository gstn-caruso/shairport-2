require "minitest/autorun"
require_relative "ffmpeg_test_support"
require "shairport2/native/ffmpeg_channel_layout"

class FFmpegChannelLayoutTest < Minitest::Test
  Native = Shairport2::Native::FFmpegChannelLayout

  def test_layout_parsing_uses_ffmpeg_grammar_and_masks
    assert_equal({ channels: 2, mask: 3 }, Native.channel_layout_from_string("stereo"))
    assert_equal({ channels: 6, mask: 0x3f }, Native.channel_layout_from_string("5.1"))
    assert_equal({ channels: 8, mask: 0x63f }, Native.channel_layout_from_string("7.1"))
    assert_equal({ channels: 2, mask: 0 }, Native.channel_layout_from_string("2 channels"))
    assert_nil Native.channel_layout_from_string("not a layout")
  end

  def test_channel_names_use_reference_enumeration_bounds
    names = Native.supported_channel_names
    assert_includes names, "FL"
    assert_includes names, "BFL"
    refute_includes names, "BFR"
    refute_includes names, "FM"
  end
  def test_public_layout_abi_and_channel_bounds_match_headers
    source = <<~C
      #include <stddef.h>
      #include <stdio.h>
      #include <libavutil/channel_layout.h>
      int main(void) {
        printf("%zu %zu %zu %zu %zu %d %d %d %d",
               sizeof(AVChannelLayout), offsetof(AVChannelLayout, order),
               offsetof(AVChannelLayout, nb_channels), offsetof(AVChannelLayout, u),
               offsetof(AVChannelLayout, opaque), AV_CHAN_NONE, AV_CHAN_BOTTOM_FRONT_RIGHT,
               AV_CHANNEL_ORDER_NATIVE, AV_CHANNEL_ORDER_AMBISONIC);
      }
    C
    Dir.mktmpdir("shairport-layout-abi-") do |directory|
      output = File.join(directory, "probe")
      FFmpegTestSupport.command(ENV.fetch("CC", "cc"), "-x", "c", "-", "-o", output, input: source)
      actual = FFmpegTestSupport.command(output).split.map { |value| Integer(value) }
      assert_equal [Native::Layout.size, Native::Layout.offset_of(:order),
                    Native::Layout.offset_of(:nb_channels), Native::Layout.offset_of(:mask),
                    Native::Layout.offset_of(:opaque), Native::CHANNEL_NONE,
                    Native::CHANNEL_BOTTOM_FRONT_RIGHT, Native::ORDER_NATIVE,
                    Native::ORDER_AMBISONIC], actual
    end
  end
end
