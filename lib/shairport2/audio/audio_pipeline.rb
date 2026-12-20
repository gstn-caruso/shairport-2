require_relative "audio_decoder"
require_relative "audio_input_state"
require_relative "queued_audio_packet"
require_relative "output_selector"
require_relative "resampler"
require_relative "playback_samples"
require_relative "../volume/volume_control"

module Shairport2
  module Audio
    # Per-session codec, resampler and encoder. The output device belongs to
    # the application; session ownership decides when its stream can be used.
    class AudioPipeline
      RANDOM_LIMIT = 1 << 64

      attr_reader :input_audio, :selected_output

      def initialize(settings:, output:, volume:, random: -> { Random.rand(RANDOM_LIMIT) },
                     choose: ->(frames) { Random.rand(1...(frames - 1)) }, decode_error: nil)
        @settings = settings
        @output = output
        @volume = volume
        @decode_error = decode_error
        @decoder = AudioDecoder.new
        @input_audio = AudioInputState.new
        @resampler = Resampler.new
        @encoder = PcmEncoder.new(random: random)
        @samples = PlaybackSamples.new(choose: choose)
        @selector = OutputSelector.new(capabilities: settings.output.capabilities,
                                       volume_settings: settings.volume, playback_mode: settings.playback.mode)
      end

      def prepare_decoder(format)
        @input_audio.record_packet_shape(format)
        prepared = @decoder.prepare(format)
        @input_audio.record_decoded_format(format) if prepared == :changed
        prepared
      end

      def decode_packet(format:, sequence:, timestamp:, timestamp_gap:, bytes:, muted: false)
        prepare_decoder(format)
        frame = begin
          @decoder.decode(bytes)
        rescue AudioError => error
          @decode_error&.call(error, bytes.bytesize) unless error.kind == :packet_too_short
          nil
        end
        packet = QueuedAudioPacket.new(format: format, sequence: sequence, timestamp: timestamp,
                                       timestamp_gap: timestamp_gap, frame: frame)
        packet.mute if muted
        packet
      end

      def configure(format, sample_format)
        return @selected_output if @configured_input == [format, sample_format]

        chosen = @selector.choose(format) { |candidate| @output.supports_output?(candidate) }
        raise AudioError.new(:backend_rejected) unless chosen

        sync_master = @settings.output.sync_master_volume && !@settings.volume.ignore_volume_control
        device_channels = @output.configure(rate: chosen.sample_rate, channels: chosen.channels,
                                            sample_format: chosen.sample_format,
                                            buffer_frames: chosen.sample_rate / 10,
                                            sync_master_volume: sync_master)
        channel_settings = @settings.channels
        input_layout = case format.channels
                       when 6 then channel_settings.six_channel_layout_mask
                       when 8 then channel_settings.eight_channel_layout_mask
                       else 3 # AV_CH_LAYOUT_STEREO
                       end
        converted = OutputFormat.new(rate: chosen.sample_rate, channels: chosen.channels,
          input_layout: input_layout, mixdown: channel_settings.mixdown_enabled,
          mixdown_layout: channel_settings.mixdown_layout_mask,
          mapping_enabled: channel_settings.output_channel_mapping_enabled,
          channel_names: channel_settings.output_channel_map, device_names: device_channels.join(" "))
        @resampler.configure(format, sample_format, converted)
        shape = @resampler.output_shape
        unless @encoder.configure(sample_format: chosen.sample_format, channels: shape.channels,
                                  effective_input_bits: shape.effective_bits)
          raise AudioError.new(:unsupported_pcm)
        end

        @configured_input = [format, sample_format]
        @selected_output = chosen
      end

      def convert_packet(packet)
        configure(packet.format, packet.sample_format_for_conversion)
        packet.convert_with(@resampler)
        packet.converted_audio
      end

      def encode(converted, correction:, volume_snapshot: @volume.pcm_snapshot)
        unless @samples.prepare(converted, @settings.playback.mode)
          raise AudioError.new(:invalid_frame)
        end

        begin_pcm_frame(volume_snapshot)
        encoded = @samples.encode(@encoder, correction)
        volume_snapshot.software_muted && encoded.frames.positive? ? @encoder.silence(encoded.frames) : encoded
      end

      def silence(frames, policy: :automatic)
        begin_pcm_frame(@volume.pcm_snapshot)
        @encoder.silence(frames, policy: policy)
      end

      def submit(encoded, skip_frames: 0)
        return 0 if encoded.frames.zero? || skip_frames >= encoded.frames

        raise ArgumentError, "Negative PCM prefix discard" if skip_frames.negative?

        bytes_per_frame = encoded.bytes.bytesize / encoded.frames
        @output.play(encoded.bytes.byteslice(skip_frames * bytes_per_frame..))
      end

      def current_format
        @decoder.current_format
      end

      def retained_frames
        @resampler.retained_frames
      end

      def flush
        pending = @resampler.flush
        @output.flush if @selected_output
        pending
      end

      def reset_for_play
        @encoder.reset
        @volume.reset_gain_for_play
        @input_audio.begin_playback
        @configured_input = nil
      end

      def close
        @decoder.close
        @resampler.close
        @configured_input = @selected_output = nil
      end

      private

      def begin_pcm_frame(snapshot)
        @encoder.begin_frame(gain_fixed16: snapshot.gain_fixed16, mono: @settings.playback.mode == :mono)
      end
    end
  end
end
