module Shairport2
  module Audio
    AudioFormat = Data.define(:ssrc, :codec, :sample_rate, :channels, :sample_bits,
                              :suggested_sample_format, :name) do
      def self.from_ssrc(ssrc)
        FORMATS[ssrc]
      end

      def aac?
        codec == :aac
      end

      def frames_per_packet
        aac? ? 1024 : 352
      end

      def aac_channel_configuration
        channels == 8 ? 7 : channels
      end

      FORMATS = [
        new(0x0000face, :alac, 44_100, 2, 16, :s16, "ALAC/44100/S16_LE/2".freeze),
        new(0x15000000, :alac, 48_000, 2, 24, :s24, "ALAC/48000/S24_LE/2".freeze),
        new(0x16000000, :aac, 44_100, 2, 24, :s32, "AAC/44100/F24/2".freeze),
        new(0x17000000, :aac, 48_000, 2, 24, :s32, "AAC/48000/F24/2".freeze),
        new(0x27000000, :aac, 48_000, 6, 24, :s32, "AAC/48000/F24/5.1".freeze),
        new(0x28000000, :aac, 48_000, 8, 24, :s32, "AAC/48000/F24/7.1".freeze)
      ].to_h { |format| [format.ssrc, format] }.freeze
    end
  end
end
