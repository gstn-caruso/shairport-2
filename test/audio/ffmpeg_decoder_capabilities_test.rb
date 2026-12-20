require "minitest/autorun"
require_relative "ffmpeg_test_support"
require "shairport2/native/ffmpeg_decoder_capabilities"

class FFmpegDecoderCapabilitiesTest < Minitest::Test
  def test_aac_decoder_advertises_planar_float_support
    assert Shairport2::Native::FFmpegDecoderCapabilities.aac_fltp_supported?
  end
  def test_codec_ids_and_sample_format_config_match_headers
    source = <<~C
      #include <stdio.h>
      #include <libavcodec/avcodec.h>
      int main(void) {
        printf("%d %d", AV_CODEC_ID_AAC, AV_CODEC_ID_ALAC);
      #if LIBAVCODEC_VERSION_INT >= AV_VERSION_INT(61, 13, 100)
        printf(" %d", AV_CODEC_CONFIG_SAMPLE_FORMAT);
      #endif
      }
    C
    Dir.mktmpdir("shairport-codec-abi-") do |directory|
      executable = File.join(directory, "probe")
      FFmpegTestSupport.command(ENV.fetch("CC", "cc"), "-x", "c", "-", "-o", executable, input: source)
      actual = FFmpegTestSupport.command(executable).split.map { |value| Integer(value) }
      native = Shairport2::Native::FFmpegDecoderCapabilities
      assert_equal [native::AAC_CODEC_ID, native::ALAC_CODEC_ID], actual.first(2)
      assert_equal native::SAMPLE_FORMAT_CONFIG, actual.last if actual.size == 3
    end
  end
end
