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
        @frames = []
      end

      def prepare(audio, mode)
        @frames = []
        return audio.bytes.empty? if audio.frames.zero?

        shape = audio.shape
        return false unless shape.channels.positive? && [16, 32].include?(shape.sample_bits) &&
                            audio.bytes.bytesize == audio.frames * shape.bytes_per_frame

        samples = if shape.sample_bits == 16
                    audio.bytes.unpack("s*").map { |sample| sample << 16 }
                  else
                    audio.bytes.unpack("l*")
                  end
        @frames = samples.each_slice(shape.channels).map do |frame|
          shape.channels == 2 ? stereo_frame(frame, mode) : frame
        end
        true
      end

      def encode(encoder, correction)
        return EncodedPcm.new("".b.freeze, 0) if @frames.size < 3

        delta = correction.effective_for(@frames.size)
        if correction.style == :basic
          encode_basic(encoder, delta)
        else
          encode_vernier(encoder, delta)
        end
        encoder.finish_frame
      end

      private

      def stereo_frame(frame, mode)
        left, right = frame
        case mode
        when :mono
          mono = (left + right) >> 1
          [mono, mono]
        when :reverse_stereo then [right, left]
        when :left_only then [left, left]
        when :right_only then [right, right]
        else frame
        end
      end

      def encode_basic(encoder, delta)
        corrected_at = delta.zero? ? @frames.size : @choose.call(@frames.size)
        if !delta.zero? && !(1...(@frames.size - 1)).cover?(corrected_at)
          raise RangeError, "Basic correction requires an interior frame"
        end
        @frames.each_with_index do |frame, index|
          if index == corrected_at
            next if delta.negative?

            @frames[index - 1].zip(frame).each do |before, after|
              encoder.append_sample(truncate_division(before + after, 2))
            end
          end
          frame.each { |sample| encoder.append_sample(sample) }
        end
      end

      def encode_vernier(encoder, delta)
        if delta.zero?
          @frames.each { |frame| frame.each { |sample| encoder.append_sample(sample) } }
          return
        end

        output_frames = @frames.size + delta
        one = 1 << 32
        step = one * (@frames.size - 1) / (output_frames - 1)
        position = 0
        output_frames.times do
          before = [position >> 32, @frames.size - 1].min
          after = [before + 1, @frames.size - 1].min
          after_weight = position & 0xffffffff
          @frames[before].zip(@frames[after]).each do |left, right|
            interpolated = truncate_division(left * (one - after_weight) + right * after_weight, one)
            encoder.append_sample(interpolated)
          end
          position += step
        end
      end

      def truncate_division(numerator, denominator)
        numerator.negative? ? -(-numerator / denominator) : numerator / denominator
      end
    end
  end
end
