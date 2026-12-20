require_relative "converted_audio"
require_relative "pcm_encoder"

module Shairport2
  module Audio
    Correction = Data.define(:style, :delta) do
      def effective_for(frames)
        return 0 if frames < 100

        if style == :basic
          delta.clamp(-1, 1)
        else
          (-20..20).cover?(delta) ? delta : 0
        end
      end
    end

    class PlaybackSamples
      def initialize(choose:)
        raise ArgumentError, "Basic correction requires an index chooser" unless choose.respond_to?(:call)

        @choose = choose
        @samples = []
        @frame_count = 0
      end

      def prepare(audio, mode)
        @samples = []
        @frame_count = 0
        return audio.bytes.empty? if audio.frames.zero?

        shape = audio.shape
        return false unless shape.channels.positive? && [16, 32].include?(shape.sample_bits) &&
                            audio.bytes.bytesize == audio.frames * shape.bytes_per_frame

        @samples = if shape.sample_bits == 16
                     audio.bytes.unpack("s*").map! { |sample| sample * 65_536 }
                   else
                     audio.bytes.unpack("l*")
                   end
        @channels = shape.channels
        @frame_count = audio.frames
        apply_stereo_mode(mode) if @channels == 2 && mode != :stereo
        true
      end

      def encode(encoder, correction)
        return EncodedPcm.new("".b.freeze, 0) if @frame_count < 3

        delta = correction.effective_for(@frame_count)
        if delta.zero?
          encoder.append_samples(@samples)
        elsif correction.style == :basic
          encode_basic(encoder, delta)
        else
          encode_vernier(encoder, delta)
        end
        encoder.finish_frame
      end

      private

      def apply_stereo_mode(mode)
        @frame_count.times do |index|
          offset = index * 2
          left, right = @samples[offset], @samples[offset + 1]
          case mode
          when :mono
            @samples[offset] = @samples[offset + 1] = (left + right) >> 1
          when :reverse_stereo
            @samples[offset], @samples[offset + 1] = right, left
          when :left_only
            @samples[offset + 1] = left
          when :right_only
            @samples[offset] = right
          end
        end
      end

      def encode_basic(encoder, delta)
        corrected_at = @choose.call(@frame_count)
        unless (1...(@frame_count - 1)).cover?(corrected_at)
          raise RangeError, "Basic correction requires an interior frame"
        end
        offset = corrected_at * @channels
        encoder.append_samples(@samples.first(offset))
        if delta.negative?
          offset += @channels
        else
          mean = Array.new(@channels) do |channel|
            before = @samples[offset - @channels + channel]
            after = @samples[offset + channel]
            truncate_division(before + after, 2)
          end
          encoder.append_samples(mean)
        end
        encoder.append_samples(@samples.drop(offset))
      end

      def encode_vernier(encoder, delta)
        output_frames = @frame_count + delta
        one = 1 << 32
        last = @frame_count - 1
        step = one * last / (output_frames - 1)
        output = Array.new(output_frames * @channels)
        position = 0
        index = 0
        output_frames.times do
          before_frame = [position >> 32, last].min
          before = before_frame * @channels
          after = [before_frame + 1, last].min * @channels
          after_weight = position & 0xffffffff
          @channels.times do |channel|
            left = @samples[before + channel]
            right = @samples[after + channel]
            # left + (right - left) * weight / 2^32, with signed
            # truncation toward zero applied to the complete expression.
            fraction = (right - left) * after_weight
            interpolated = left + (fraction >> 32)
            interpolated += 1 if interpolated.negative? && (fraction & 0xffffffff).nonzero?
            output[index] = interpolated
            index += 1
          end
          position += step
        end
        encoder.append_samples(output)
      end

      def truncate_division(numerator, denominator)
        numerator.negative? ? -(-numerator / denominator) : numerator / denominator
      end
    end
  end
end
