require_relative "audio_error"

module Shairport2
  module Audio
    EncodedPcm = Data.define(:bytes, :frames)

    class PcmEncoder
      Encoding = Data.define(:bits, :bytes, :little_endian, :sign_extend, :bias)
      NATIVE_LITTLE_ENDIAN = [1].pack("I").bytes.first == 1
      ENCODINGS = {
        s8: Encoding.new(8, 1, true, false, 0),
        u8: Encoding.new(8, 1, true, false, 128),
        s16_le: Encoding.new(16, 2, true, false, 0),
        s16_be: Encoding.new(16, 2, false, false, 0),
        s24_le: Encoding.new(24, 4, true, false, 0),
        s24_be: Encoding.new(24, 4, false, false, 0),
        s24_3le: Encoding.new(24, 3, true, false, 0),
        s24_3be: Encoding.new(24, 3, false, false, 0),
        s32_le: Encoding.new(32, 4, true, false, 0),
        s32_be: Encoding.new(32, 4, false, false, 0),
        s16: Encoding.new(16, 2, NATIVE_LITTLE_ENDIAN, true, 0),
        s24: Encoding.new(24, 4, NATIVE_LITTLE_ENDIAN, true, 0),
        s32: Encoding.new(32, 4, NATIVE_LITTLE_ENDIAN, true, 0)
      }.freeze
      SAMPLE_MINIMUM = -(1 << 31)
      SAMPLE_MAXIMUM = (1 << 31) - 1
      GAIN_MINIMUM = -(1 << 47)
      GAIN_MAXIMUM = (1 << 47) - 1

      def initialize(random:)
        raise ArgumentError, "PCM encoding requires a random source" unless random.respond_to?(:call)

        @random = random
        reset
      end

      def configure(sample_format:, channels:, effective_input_bits:)
        encoding = ENCODINGS[sample_format]
        return false unless encoding && channels.positive?

        @encoding = encoding
        @channels = channels
        @effective_input_bits = effective_input_bits
        @sample_shift = 32 - encoding.bits
        @dither_mask = (1 << (64 - encoding.bits)) - 1
        @output_mask = (1 << encoding.bits) - 1
        @zero_extend = encoding.bytes * 8 > encoding.bits && !encoding.sign_extend
        @pack_format = case encoding.bytes
                       when 1 then "C*"
                       when 2 then encoding.little_endian ? "S<*" : "S>*"
                       when 4 then encoding.little_endian ? "L<*" : "L>*"
                       end
        true
      end

      def begin_frame(gain_fixed16:, mono:)
        @gain = gain_fixed16
        @mono = mono
        @bytes.clear
      end

      def dithers?
        @encoding && (@gain != 0x10000 || @mono || @effective_input_bits > @encoding.bits)
      end

      def append_sample(sample)
        ensure_configured
        value = dithers? ? dithered_sample(sample) : unity_sample(sample)
        append_value(value)
      end

      def append_samples(samples)
        ensure_configured
        values = if dithers?
                   samples.map { |sample| dithered_sample(sample) }
                 else
                   unity_samples(samples)
                 end
        append_values(values)
      end

      def finish_frame
        ensure_configured
        frame_bytes = @encoding.bytes * @channels
        raise AudioError.new(:incomplete_pcm_frame) unless (@bytes.bytesize % frame_bytes).zero?

        result = EncodedPcm.new(@bytes.freeze, @bytes.bytesize / frame_bytes)
        @bytes = "".b
        result
      end

      def silence(frames, policy: :automatic)
        ensure_configured
        raise ArgumentError, "Invalid frame count" if frames.negative?

        @bytes.clear
        dither = policy == :enabled || (policy == :automatic && dithers?)
        count = frames * @channels
        if dither
          append_values(Array.new(count) { dithered_sample(0) })
        else
          # The random stream advances even when silence is not dithered.
          count.times { @previous_random = @random.call }
          append_value(@encoding.bias)
          @bytes *= count
        end
        finish_frame
      end

      def reset
        @bytes = "".b
        @previous_random = 0
        @gain = 0x10000
        @mono = false
      end

      private

      def ensure_configured
        raise AudioError.new(:not_configured) unless @encoding
      end

      def unity_sample(sample)
        value = (sample.clamp(SAMPLE_MINIMUM, SAMPLE_MAXIMUM) >> @sample_shift) + @encoding.bias
        @zero_extend ? value & @output_mask : value
      end

      def unity_samples(samples)
        if @sample_shift.zero?
          samples.map { |sample| sample.clamp(SAMPLE_MINIMUM, SAMPLE_MAXIMUM) }
        else
          samples.map { |sample| unity_sample(sample) }
        end
      end

      def dithered_sample(sample)
        product = sample * @gain
        # The reference multiplies by 2^16, clips to signed 64 bits, adds
        # dither and clips again. Quantization discards at least 32 low bits.
        # Keep the signed upper 48 bits and the remainder of positive clipping
        # to obtain the identical result without creating 64-bit intermediates.
        remainder = product > GAIN_MAXIMUM ? 0xffff : 0
        product = product.clamp(GAIN_MINIMUM, GAIN_MAXIMUM)
        random = @random.call
        noise = (random & @dither_mask) - (@previous_random & @dither_mask)
        @previous_random = random
        product = (product + ((noise + remainder) >> 16)).clamp(GAIN_MINIMUM, GAIN_MAXIMUM)
        value = (product >> (16 + @sample_shift)) + @encoding.bias
        @zero_extend ? value & @output_mask : value
      end

      def append_values(values)
        if @pack_format
          values.pack(@pack_format, buffer: @bytes)
        else
          values.each { |value| append_value(value) }
        end
      end

      def append_value(value)
        @encoding.bytes.times do |byte|
          shift = @encoding.little_endian ? byte * 8 : (@encoding.bytes - byte - 1) * 8
          @bytes << ((value >> shift) & 0xff)
        end
      end
    end
  end
end
