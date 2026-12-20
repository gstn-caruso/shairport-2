require_relative "airplay_volume"

module Shairport2
  module Volume
    VolumeRange = Data.define(:minimum_cb, :maximum_cb)
    OutputVolumeCapabilities = Data.define(:range, :can_set_hardware_volume) do
      def initialize(range: nil, can_set_hardware_volume: false)
        super
      end
    end

    VolumePlan = Data.define(:hardware_attenuation_cb, :software_attenuation_cb, :scaled_attenuation_cb,
                             :gain_fixed16, :request_mute, :unmute, :maximum_ignored, :range_ignored) do
      def initialize(hardware_attenuation_cb: nil, software_attenuation_cb: 0, scaled_attenuation_cb: 0,
                     gain_fixed16: nil, request_mute: false, unmute: false,
                     maximum_ignored: false, range_ignored: false)
        super
      end
    end

    module VolumePolicy
      def self.plan(level, settings, output)
        ranges = EffectiveRanges.new(settings, output)
        plan = ranges.initial_plan
        return plan.with(request_mute: !settings.ignore_volume_control) if level.mute?

        scaled = settings.ignore_volume_control ? ranges.maximum : attenuation(level, ranges.maximum, ranges.minimum, settings.profile)
        ranges.allocate(plan.with(scaled_attenuation_cb: scaled, unmute: true),
                        settings.hardware_priority, output.can_set_hardware_volume)
      end

      def self.attenuation(requested, upper, lower, profile)
        return lower unless requested.playable?

        level = requested.value
        maximum = upper.to_i
        minimum = lower.to_i
        case profile
        when :flat
          (maximum - minimum) * (30.0 + level) / 30 + minimum
        when :dasl_tapered
          fraction = 1 - level / -30.0
          flat = minimum + (maximum - minimum) * fraction
          return lower if fraction <= 0

          [maximum, [flat, maximum + 1000 * Math.log10(fraction) / Math.log10(2)].max].min
        else
          range = maximum - minimum
          # The first slope in the reference uses integer division.
          first_slope = -(range / 2).to_f
          lines = [[0, first_slope], [-5, first_slope - (range + first_slope) / 2], [-17, -range.to_f]]
          result = 0
          lines.each do |start, end_at|
            if level <= start
              result = [result, end_at * (level - start) / (-30 - start)].min
            end
          end
          result + maximum
        end
      end
      private_class_method :attenuation

      class EffectiveRanges
        def initialize(settings, output)
          @hardware = !output.range.nil?
          @software = !@hardware
          @software_maximum = 0
          @software_minimum = -9630
          @maximum_ignored = @range_ignored = false
          if @hardware
            negotiate_hardware(settings, output.range)
          else
            negotiate_software(settings)
          end
        end

        def maximum
          if @hardware && @software
            @hardware_maximum - @hardware_minimum + @software_maximum - @software_minimum
          elsif @hardware
            @hardware_maximum
          else
            @software_maximum
          end
        end

        def minimum
          if @hardware && @software
            0
          elsif @hardware
            @hardware_minimum
          else
            @software_minimum
          end
        end

        def initial_plan
          VolumePlan.new(maximum_ignored: @maximum_ignored, range_ignored: @range_ignored)
        end

        def allocate(plan, hardware_priority, can_set_hardware_volume)
          scaled = plan.scaled_attenuation_cb
          software = 0
          hardware = nil
          if @hardware && @software
            if hardware_priority
              software_range = @software_maximum - @software_minimum
              if software_range > scaled
                software = @software_minimum + scaled
                hardware = @hardware_minimum
              else
                software = @software_maximum
                hardware = @hardware_minimum + scaled - software_range
              end
            else
              hardware_range = @hardware_maximum - @hardware_minimum
              if hardware_range > scaled
                hardware = @hardware_minimum + scaled
                software = @software_minimum
              else
                hardware = @hardware_maximum
                software = @software_minimum + scaled - hardware_range
              end
            end
          elsif @hardware
            hardware = scaled
          else
            software = scaled
          end
          gain = if @software
                   (65_536.0 * 10**(software / 2000.0)).to_i
                 elsif @hardware && can_set_hardware_volume
                   65_536
                 end
          plan.with(hardware_attenuation_cb: can_set_hardware_volume ? hardware : nil,
                    software_attenuation_cb: software, gain_fixed16: gain)
        end

        private

        def negotiate_hardware(settings, range)
          @hardware_maximum = range.maximum_cb
          @hardware_minimum = range.minimum_cb
          if settings.maximum_db
            requested = settings.maximum_db * 100
            if requested.between?(@hardware_minimum, @hardware_maximum)
              @hardware_maximum = settings.maximum_db.to_i * 100
            elsif !settings.range_db.zero?
              @hardware_maximum = @hardware_minimum
              @software_maximum = (requested - @hardware_minimum).to_i
            else
              @maximum_ignored = true
            end
          end
          return if settings.range_db.zero?

          desired = (settings.range_db * 100).to_i
          hardware_range = @hardware_maximum - @hardware_minimum
          if desired > hardware_range
            @software = true
            remaining = desired - hardware_range
            if @software_maximum - remaining < @software_minimum
              @range_ignored = true
            else
              @software_minimum = @software_maximum - remaining
            end
          else
            @hardware_minimum = @hardware_maximum - desired
          end
        end

        def negotiate_software(settings)
          if settings.maximum_db && (settings.maximum_db * 100).between?(@software_minimum, @software_maximum)
            @software_maximum = settings.maximum_db.to_i * 100
          end
          return if settings.range_db.zero?

          desired = (settings.range_db * 100).to_i
          if desired > @software_maximum - @software_minimum
            @range_ignored = true
          else
            @software_minimum = @software_maximum - desired
          end
        end
      end
      private_constant :EffectiveRanges
    end
  end
end
