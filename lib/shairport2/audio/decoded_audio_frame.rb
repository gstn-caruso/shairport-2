module Shairport2
  module Audio
    DecodedAudioFrame = Data.define(:frames, :sample_rate, :channels, :sample_format, :planes)
  end
end
