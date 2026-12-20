require_relative "volume_policy"

module Shairport2
  module Volume
    class SharedVolumeLevel
      def initialize(initial = AirPlayVolume.new(-24))
        @mutex = Mutex.new
        @level = initial
      end

      def remember(level)
        @mutex.synchronize { @level = level }
      end

      def current
        @mutex.synchronize { @level }
      end
    end

    PcmVolumeSnapshot = Data.define(:gain_fixed16, :software_muted)

    class VolumeControl
      def initialize
        @mutex = Mutex.new
        @effects_mutex = Mutex.new
        @pcm = PcmVolumeSnapshot.new(65_536, false)
      end

      def perform_effects(&action)
        @effects_mutex.synchronize(&action)
      end

      def remember_level(level)
        @mutex.synchronize { @own_level = level }
      end

      def remembered_level
        @mutex.synchronize { @own_level }
      end

      def suggested_level(shared)
        remembered_level || shared.current
      end

      def apply(plan, hardware_mute_succeeded)
        @mutex.synchronize do
          gain = plan.gain_fixed16 || @pcm.gain_fixed16
          muted = @pcm.software_muted || (plan.request_mute && !hardware_mute_succeeded)
          muted = false if plan.unmute
          @pcm = PcmVolumeSnapshot.new(gain, muted)
        end
      end

      def reset_gain_for_play
        @mutex.synchronize { @pcm = @pcm.with(gain_fixed16: 65_536) }
      end

      def pcm_snapshot
        @mutex.synchronize { @pcm }
      end
    end
  end
end
