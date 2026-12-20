module Shairport2
  PlaybackSettings = Data.define(:mode, :fixed_latency_frames, :fixed_latency_offset_frames,
                                 :buffer_start_fill_packets, :minimum_free_buffer_headroom_packets) do
    def self.read_mode(configuration, diagnostics)
      value = configuration.lookup("general.playback_mode")&.value || "stereo"
      mode = case value.downcase
             when "stereo" then :stereo
             when "mono" then :mono
             when "reverse stereo" then :reverse_stereo
             when "both left" then :left_only
             when "both right" then :right_only
             else
               diagnostics.reject("Invalid playback_mode choice \"#{value}\". It should be \"stereo\" (default), \"mono\", " \
                                  "\"reverse stereo\", \"both left\", \"both right\"")
             end
      new(mode: mode, fixed_latency_frames: 0, fixed_latency_offset_frames: 11025,
          buffer_start_fill_packets: 220, minimum_free_buffer_headroom_packets: 125)
    end

    def with_fixed_latency_from(configuration)
      setting = configuration.lookup("latencies.default")
      return self unless setting

      with(fixed_latency_frames: setting.value.truncate & 0xffffffff)
    end

    def validate_fixed_latency(diagnostics)
      maximum = 1024 * 352 - 22050
      return if fixed_latency_frames.zero? || fixed_latency_frames.between?(4410, maximum)

      diagnostics.reject("An out-of-range fixed latency has been specified. It must be between 4410 and #{maximum} " \
                         "(at 44100 frames per second).")
    end
  end
end
