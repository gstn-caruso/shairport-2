require_relative "audio_format"

module Shairport2
  module Audio
    SelectedOutput = Data.define(:sample_rate, :channels, :sample_format)

    class OutputSelector
      RATES = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000,
               64_000, 32_000, 22_050, 16_000, 11_025, 8000, 5512].freeze
      NATIVE_LITTLE = [1].pack("I").bytes.first == 1
      WIDTH_FORMATS = {
        s16: %i[s16_le s16_be].freeze,
        s24: %i[s24_le s24_be s24_3le s24_3be].freeze,
        s32: %i[s32_le s32_be].freeze
      }.freeze

      def initialize(capabilities:, volume_settings:, playback_mode:)
        @capabilities = capabilities
        @volume_settings = volume_settings
        @playback_mode = playback_mode
      end

      def choose(input)
        return unless (1..8).cover?(input.channels) && input.sample_rate.positive?

        channel_order(input.channels).each do |channels|
          rate_order(input.sample_rate).each do |rate|
            preferred = exact_format?(input, rate, channels) ? input.suggested_sample_format : :s32
            format_order(preferred).each do |format|
              next unless @capabilities.formats.include?(format)

              candidate = SelectedOutput.new(rate, channels, format)
              if yield candidate
                # The reference's packed output format stores rate / 2.
                return candidate.with(sample_rate: rate & ~1)
              end
            end
          end
        end
        nil
      end

      private

      def channel_order(channels)
        order = (channels..8).to_a + (1...channels).to_a.reverse
        order & @capabilities.channel_counts
      end

      def rate_order(rate)
        multiples = []
        multiple = rate
        while multiple <= 384_000
          multiples << multiple
          multiple *= 2
        end
        higher = RATES.select { |candidate| candidate > rate }
        lower = RATES.reverse.select { |candidate| candidate < rate }
        (multiples + higher + lower).uniq & @capabilities.sample_rates
      end

      def exact_format?(input, rate, channels)
        @volume_settings.ignore_volume_control && @volume_settings.maximum_db.nil? &&
          rate == input.sample_rate && channels >= input.channels && @playback_mode != :mono
      end

      def format_order(preferred)
        widths = case preferred
                 when :s16 then %i[s16 s24 s32]
                 when :s24 then %i[s24 s32 s16]
                 else %i[s32 s24 s16]
                 end
        widths.flat_map do |width|
          formats = WIDTH_FORMATS.fetch(width)
          NATIVE_LITTLE ? formats : formats.each_slice(2).flat_map(&:reverse)
        end + %i[s8 u8]
      end
    end
  end
end
