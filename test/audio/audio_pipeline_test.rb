require "minitest/autorun"
require_relative "ffmpeg_test_support"
ENV["SHAIRPORT2_FFMPEG_ACCESSORS"] ||= FFmpegTestSupport.compile_accessors
require "shairport2/audio/audio_pipeline"
require "shairport2/configuration/configuration_loader"
require "shairport2/application/startup_options"

class AudioPipelineTest < Minitest::Test
  Audio = Shairport2::Audio
  Volume = Shairport2::Volume

  class Output
    attr_reader :configuration, :played

    def initialize
      @played = []
    end

    def supports_output?(candidate)
      [:s16_le, :s32_le].include?(candidate.sample_format)
    end

    def configure(**configuration)
      @configuration = configuration
      %w[FL FR]
    end

    def play(bytes)
      @played << bytes
      bytes.bytesize / 8
    end

    def flush
      @played.clear
    end
  end

  def test_decoder_to_pcm_pipeline_uses_configured_software_volume
    settings = Shairport2::ConfigurationLoader.load(Shairport2::StartupOptions.parse([]),
                                                      default_path: "/nonexistent/shairport2-audio-config")
    volume = Volume::VolumeControl.new
    output = Output.new
    pipeline = Audio::AudioPipeline.new(settings: settings, output: output, volume: volume, random: -> { 0 })
    format = Audio::AudioFormat.from_ssrc(0x0000face)
    channels = [Array.new(352) { |i| (i - 176) * 30 }, Array.new(352, 1000)]
    bytes = FFmpegTestSupport.alac_packet(sample_rate: format.sample_rate, channels: channels)
    packet = pipeline.decode_packet(format: format, sequence: 4, timestamp: 100, timestamp_gap: 0, bytes: bytes)
    assert_equal 352, packet.samples_decoded
    assert pipeline.input_audio.decoded_format_valid?
    converted = pipeline.convert_packet(packet)
    assert_equal 352, converted.frames
    assert_equal :s32_le, pipeline.selected_output.sample_format
    volume.apply(Volume::VolumePlan.new(gain_fixed16: 0x8000, unmute: true), false)
    pcm = pipeline.encode(converted, correction: Audio::Correction.new(:basic, 0))
    expected = channels.transpose.flatten.map { |sample| sample << 15 }
    assert_equal expected, pcm.bytes.unpack("l<*")
    assert_equal 350, pipeline.submit(pcm, skip_frames: 2)
    assert_equal expected.drop(4), output.played.last.unpack("l<*")
    volume.apply(Volume::VolumePlan.new(request_mute: true), false)
    muted_pcm = pipeline.encode(converted, correction: Audio::Correction.new(:basic, 0))
    assert_equal [0], muted_pcm.bytes.unpack("l<*").uniq
    pipeline.flush
    assert_empty output.played
  ensure
    pipeline&.close
  end
end
