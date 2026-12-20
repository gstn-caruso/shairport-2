module Shairport2
  module Audio
    NativePcmShape = Data.define(:channels, :sample_bits, :effective_bits) do
      def bytes_per_frame
        channels * sample_bits / 8
      end
    end

    ConvertedAudio = Data.define(:bytes, :frames, :retained_frames, :shape)
  end
end
