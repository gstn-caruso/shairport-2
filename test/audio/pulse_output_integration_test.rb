require "minitest/autorun"
require_relative "pulse_test_support"
require_relative "ffmpeg_test_support"
ENV["SHAIRPORT2_FFMPEG_ACCESSORS"] ||= FFmpegTestSupport.compile_accessors
require "shairport2/audio/pulse_output"
require "shairport2/audio/audio_decoder"
require "shairport2/audio/resampler"

class PulseOutputIntegrationTest < Minitest::Test
  Audio = Shairport2::Audio

  def test_queued_pcm_reaches_the_server_without_further_playback_calls
    skip "PipeWire, WirePlumber and pactl are required for an isolated playback server" unless PulseTestSupport.available?

    PulseTestSupport.with_private_server do |environment|
      output = Audio::PulseOutput.new(server: environment.fetch("PULSE_SERVER"), sink: "shairport_test")
      begin
        output.configure(rate: 48_000, channels: 2, sample_bits: 16, buffer_frames: 4800)
        2.times do
          assert_equal 24_000, output.play([8000, -8000].pack("s<*") * 24_000)
          assert_operator output.queued_frames, :>, 0
          PulseTestSupport.wait_until(timeout: 5) { output.queued_frames.zero? }
          assert_equal 0, output.queued_frames
          output.flush
        end
      ensure
        output.close
      end
    end
  end

  def test_native_decode_resample_playback_volume_and_reconfiguration
    skip "PipeWire, WirePlumber and pactl are required for an isolated playback server" unless PulseTestSupport.available?

    PulseTestSupport.with_private_server do |environment|
      decoder = Audio::AudioDecoder.new
      resampler = Audio::Resampler.new
      output = Audio::PulseOutput.new(server: environment.fetch("PULSE_SERVER"), sink: "shairport_test")
      begin
        state = output.subscribe_volume
        refute state.muted
        assert_in_delta 1.0, state.unit_level, 0.0001
        PulseTestSupport.pactl(environment, "set-sink-volume", "shairport_test", "25%", "50%")
        state = PulseTestSupport.wait_until { output.poll_volume_change }
        assert_equal [16_384, 32_768], state.values
        output.set_sink_volume(unit_level: 0.8, muted: false)
        assert_in_delta 0.8, output.sink_volume.unit_level, 0.0001
        assert_in_delta 0.4, output.sink_volume.values.first.fdiv(65_536), 0.0001
        PulseTestSupport.pactl(environment, "set-sink-mute", "shairport_test", "1")
        state = PulseTestSupport.wait_until do
          change = output.poll_volume_change
          change if change&.muted
        end
        assert state.muted
        output.set_sink_volume(unit_level: 0.6, muted: false)
        refute output.sink_volume.muted

        format = Audio::AudioFormat.from_ssrc(0x0000face)
        decoder.prepare(format)
        packet = FFmpegTestSupport.alac_packet(sample_rate: format.sample_rate,
          channels: [Array.new(352) { |i| (i - 176) * 30 }, Array.new(352, 1000)])
        frame = decoder.decode(packet)
        channel_names = output.configure(rate: 48_000, channels: 2, sample_bits: 16, buffer_frames: 4800)
        assert_equal %w[FL FR], channel_names
        resampler.configure(format, frame.sample_format,
                            Audio::OutputFormat.new(rate: 48_000, channels: 2, mapping_enabled: true,
                                                    channel_names: channel_names))
        pcm = resampler.convert(frame)
        assert_equal pcm.frames, output.write(pcm.bytes)
        assert_operator output.latency_frames, :>=, 0
        output.flush
        assert_equal pcm.frames, output.write(pcm.bytes)
        if ENV["SHAIRPORT2_TEST_PULSEAUDIO"]
          # PulseAudio 17's null sink can leave an immediate short-write drain
          # pending indefinitely. A direct libpulse client reproduces the same
          # behavior. Wait for the private sink to clock the write first.
          PulseTestSupport.wait_until { output.latency_frames.zero? }
        end
        output.drain

        # The queue accepts complete frames up to one second of PCM even
        # when the asynchronous server can only consume a prefix.
        assert_equal 48_000, output.play("\0".b * 4 * 49_000)
        assert_operator output.queued_frames, :>, 0
        assert_operator output.latency_frames, :>=, output.queued_frames
        output.flush
        assert_equal 0, output.queued_frames

        [0x27000000, 0x28000000].each do |ssrc|
          format = Audio::AudioFormat.from_ssrc(ssrc)
          decoder.prepare(format)
          stream = FFmpegTestSupport.aac_stream(sample_rate: format.sample_rate, channels: format.channels)
          frame = decoder.decode(FFmpegTestSupport.adts_packets(stream).first)
          channel_names = output.configure(rate: 48_000, channels: format.channels, sample_bits: 32,
                                           buffer_frames: 4800)
          assert_equal format.channels, channel_names.size
          resampler.configure(format, frame.sample_format,
                              Audio::OutputFormat.new(rate: 48_000, channels: format.channels,
                                                      channel_names: channel_names, mapping_enabled: true))
          pcm = resampler.convert(frame)
          assert_equal pcm.frames, output.write(pcm.bytes)
          assert_operator output.latency_frames, :>=, 0
          output.flush
        end
      ensure
        output.close
        output.close
        resampler.reset
        decoder.reset
      end
    end
  end
end
