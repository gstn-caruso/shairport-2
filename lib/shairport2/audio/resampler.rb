require_relative "audio_error"
require_relative "audio_format"
require_relative "output_format"
require_relative "decoded_audio_frame"
require_relative "converted_audio"
require_relative "channel_mapping"
require_relative "../native/ffmpeg"

module Shairport2
  module Audio
    class Resampler
      NATIVE = Native::FFmpeg
      INT_MAX = (1 << 31) - 1

      def initialize
        @mutex = Mutex.new
        @retained_frames = 0
      end

      def configure(input, decoded, output)
        @mutex.synchronize do
          decoded_format = NATIVE.av_get_sample_fmt(decoded.to_s)
          if !(1..INT_MAX).cover?(output.rate) || !(1..8).cover?(output.channels) ||
             NATIVE.av_get_bytes_per_sample(decoded_format).zero?
            raise AudioError.new(:invalid_format)
          end
          replacement = [input, decoded, output].freeze
          return :unchanged if @configuration == replacement

          context, channels, mapping = build_context(input, decoded_format, output)
          release_context(@context)
          @context = context
          @converted_channels = channels
          @mapping = mapping
          @configuration = replacement
          @decoded_format = decoded_format
          @retained_frames = 0
          :changed
        end
      end

      def convert(frame)
        @mutex.synchronize do
          raise AudioError.new(:not_configured) unless @configuration

          input, decoded, = @configuration
          if !(0..INT_MAX).cover?(frame.frames) || frame.sample_format != decoded ||
             frame.channels != input.channels || frame.sample_rate != input.sample_rate
            raise AudioError.new(:invalid_frame)
          end
          planar = NATIVE.av_sample_fmt_is_planar(@decoded_format) != 0
          count = planar ? frame.channels : 1
          bytes = frame.frames * NATIVE.av_get_bytes_per_sample(@decoded_format) *
                  (planar ? 1 : frame.channels)
          unless frame.planes.size == count && frame.planes.all? { |plane| plane.bytesize == bytes }
            raise AudioError.new(:invalid_frame)
          end

          plane_buffers = []
          begin
            frame.planes.each do |plane|
              buffer = FFI::MemoryPointer.new(:uint8, [plane.bytesize, 1].max)
              plane_buffers << buffer
              buffer.put_bytes(0, plane)
            end
            FFI::MemoryPointer.new(:pointer, count) do |planes|
              planes.write_array_of_pointer(plane_buffers)
              return convert_samples(planes, frame.frames)
            end
          ensure
            plane_buffers.each(&:free)
          end
        end
      end

      def silence(frames)
        @mutex.synchronize do
          raise AudioError.new(:not_configured) unless @configuration
          raise AudioError.new(:invalid_frame) unless (0..INT_MAX).cover?(frames)

          injected = NATIVE.swr_inject_silence(@context, frames)
          raise AudioError.new(:conversion_failed, injected) if injected.negative?

          FFI::MemoryPointer.new(:pointer, 8) { |planes| return convert_samples(planes, 0) }
        end
      end

      def flush
        @mutex.synchronize do
          return 0 unless @configuration

          pending = NATIVE.swr_get_out_samples(@context, 0)
          initialized = NATIVE.swr_init(@context)
          error = pending.negative? ? pending : initialized
          raise AudioError.new(:initialization_failed, error) if error.negative?

          @retained_frames = 0
          pending
        end
      end

      def configured_for?(format)
        @mutex.synchronize { @configuration&.first == format && !@configuration.nil? }
      end

      def retained_frames
        @mutex.synchronize { @retained_frames }
      end

      def output_shape
        @mutex.synchronize { produced_shape }
      end

      def reset
        @mutex.synchronize do
          release_context(@context)
          @configuration = @context = @decoded_format = @mapping = nil
          @retained_frames = 0
        end
      end
      alias close reset

      private

      def build_context(input, decoded, output)
        with_layout(input.channels, output.input_layout) do |input_layout|
          channel_count = input.channels
          mask = output.input_layout
          if output.mixdown
            if output.mixdown_layout != 0
              mask = output.mixdown_layout
            elsif output.channels < input.channels
              channel_count = output.channels
              mask = 0
            end
          end
          with_layout(channel_count, mask) do |converted_layout|
            FFI::MemoryPointer.new(:pointer) do |holder|
              result = NATIVE.swr_alloc_set_opts2(holder, converted_layout,
                                                NATIVE.av_get_sample_fmt(intermediate_format(input)),
                                                output.rate, input_layout, decoded, input.sample_rate, 0, nil)
              context = holder.read_pointer
              result = NATIVE.swr_init(context) unless result.negative?
              if result.negative?
                release_context(context)
                raise AudioError.new(:initialization_failed, result)
              end
              begin
                names = channel_names(converted_layout)
                mapping = ChannelMapping.new(names, output.channels, enabled: output.mapping_enabled,
                                             names: output.channel_names, device_names: output.device_names)
                return [context, names.size, mapping]
              rescue Exception
                release_context(context)
                raise
              end
            end
          end
        end
      end

      def with_layout(channels, mask)
        FFI::MemoryPointer.new(:uint8, NATIVE.shairport_channel_layout_size) do |layout|
          begin
            if mask.zero?
              NATIVE.av_channel_layout_default(layout, channels)
            else
              result = NATIVE.av_channel_layout_from_mask(layout, mask)
              raise AudioError.new(:initialization_failed, result) if result.negative?
            end
            return yield layout
          ensure
            NATIVE.av_channel_layout_uninit(layout)
          end
        end
      end

      def channel_names(layout)
        Array.new(NATIVE.shairport_channel_layout_channels(layout)) do |index|
          channel = NATIVE.av_channel_layout_channel_from_index(layout, index)
          FFI::MemoryPointer.new(:char, 32) do |name|
            NATIVE.av_channel_name(name, name.size, channel)
            break name.read_string
          end
        end
      end

      def release_context(context)
        NATIVE.free_pointer(context, :swr_free)
      end

      def intermediate_format(input)
        input.sample_bits == 16 ? "s16" : "s32"
      end

      def produced_shape
        return NativePcmShape.new(0, 0, 0) unless @configuration

        input, _, output = @configuration
        NativePcmShape.new(output.channels, input.sample_bits == 16 ? 16 : 32,
                           input.aac? ? 32 : input.sample_bits)
      end

      def convert_samples(planes, frames)
        capacity = NATIVE.swr_get_out_samples(@context, frames)
        raise AudioError.new(:conversion_failed, capacity) if capacity.negative?

        shape = produced_shape
        bytes_per_frame = @converted_channels * shape.sample_bits / 8
        FFI::MemoryPointer.new(:uint8, [capacity * bytes_per_frame, 1].max) do |buffer|
          FFI::MemoryPointer.new(:pointer) do |destination|
            destination.write_pointer(buffer)
            generated = NATIVE.swr_convert(@context, destination, capacity, planes, frames)
            raise AudioError.new(:conversion_failed, generated) if generated.negative?

            @retained_frames = NATIVE.swr_get_delay(@context, @configuration.last.rate)
            bytes = @mapping.map_bytes(buffer.read_bytes(generated * bytes_per_frame), shape.sample_bits)
            return ConvertedAudio.new(bytes.freeze, generated, @retained_frames, shape)
          end
        end
      end
    end
  end
end
