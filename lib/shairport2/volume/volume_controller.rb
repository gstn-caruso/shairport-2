require_relative "volume_control"
require_relative "../audio/audio_error"

module Shairport2
  module Volume
    # The application supplies the shared and per-session state, output
    # boundary, and any command or diagnostic callbacks.
    class VolumeController
      def initialize(settings:, control:, shared:, hardware: nil, master: nil,
                     volume_hook: nil, warning: nil, output_level: nil)
        @settings = settings
        @control = control
        @shared = shared
        @hardware = hardware
        @master = master unless settings.ignore_volume_control
        @volume_hook = volume_hook
        @warning = warning
        @output_level = output_level
      end

      def apply(level, notify_hook: true, publish_shared: true)
        @volume_hook&.call(level.value) if notify_hook
        @control.perform_effects do
          if @master
            apply_master(level)
          else
            apply_policy(level)
          end
          @shared.remember(level) if publish_shared
        end
      end

      # Only the principal session reports master-volume changes. Release the
      # effects lock before sending events, since notification may block.
      def synchronize_master_volume(principal:, notification:, sleeper: ->(duration) { sleep(duration) })
        return unless @master && principal.call

        changed = previous_unit_level = nil
        @control.perform_effects do
          master = read_master
          if master && principal.call
            previous = @control.suggested_level(@shared)
            previous_unit_level = previous.unit_level
            if (previous_unit_level - master.unit_level).abs >= 0.001 || previous.mute? != master.mute?
              @control.remember_level(master)
              @shared.remember(master)
              changed = master
            end
          end
        end
        return unless changed && principal.call

        target = changed.unit_level
        still_current = -> { principal.call && @control.remembered_level == changed }
        while (target - previous_unit_level).abs > 0.1 && still_current.call
          previous_unit_level += target > previous_unit_level ? 0.09 : -0.09
          return unless notification.call(previous_unit_level)

          sleeper.call(0.01)
        end
        notification.call(target) if still_current.call
      end

      private

      def apply_master(level)
        success = false
        if level.mute? || level.playable?
          begin
            @master.set_sink_volume(unit_level: level.mute? ? nil : level.unit_level, muted: level.mute?)
            success = true
          rescue Audio::AudioError
            # The stream still runs at unity even if the server rejected a master setting.
          end
        end
        if success
          @control.remember_level(level)
        else
          @warning&.call("Could not set the PulseAudio master volume.")
        end
        @control.apply(VolumePlan.new(gain_fixed16: 65_536, unmute: true), false)
      end

      def read_master
        master = @master.sink_volume
        master.muted ? AirPlayVolume.new(-144) : AirPlayVolume.from_unit_level(master.unit_level)
      rescue Audio::AudioError
        nil
      end

      def apply_policy(level)
        capabilities = @hardware ? @hardware.volume_capabilities : OutputVolumeCapabilities.new
        plan = VolumePolicy.plan(level, @settings, capabilities)
        @warning&.call("The maximum output level is outside the range of the hardware mixer -- ignored") if plan.maximum_ignored
        @warning&.call("The range requested is too large to accommodate -- ignored.") if plan.range_ignored
        hardware_muted = plan.request_mute && @hardware && @hardware.set_muted(true)
        @hardware.set_attenuation_cb(plan.hardware_attenuation_cb) if plan.hardware_attenuation_cb
        @control.apply(plan, hardware_muted)
        @output_level&.call(plan.scaled_attenuation_cb / 100.0) unless level.mute?
        @hardware&.set_muted(false) if plan.unmute
      end
    end
  end
end
