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
      MINIMUM = -(1 << 63)
      MAXIMUM = (1 << 63) - 1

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
        append(sample, dither: dithers?, advance_random: false)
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
        (frames * @channels).times { append(0, dither: dither, advance_random: true) }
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

      def append(sample, dither:, advance_random:)
        ensure_configured
        scaled = (sample * @gain * 65_536).clamp(MINIMUM, MAXIMUM)
        if dither || advance_random
          mask = (1 << (64 - @encoding.bits)) - 1
          random = @random.call
          noise = (random & mask) - (@previous_random & mask)
          @previous_random = random
          scaled = (scaled + noise).clamp(MINIMUM, MAXIMUM) if dither
        end
        value = (scaled >> (64 - @encoding.bits)) + @encoding.bias
        unless @encoding.sign_extend
          value &= (1 << @encoding.bits) - 1
        end
        @encoding.bytes.times do |byte|
          shift = @encoding.little_endian ? byte * 8 : (@encoding.bytes - byte - 1) * 8
          @bytes << ((value >> shift) & 0xff)
        end
      end
    end
  end
end
