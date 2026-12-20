require_relative "configuration_values"

module Shairport2
  VolumeSettings = Data.define(:ignore_volume_control, :maximum_db, :range_db, :profile,
                               :hardware_priority, :default_airplay_volume) do
    def self.read_levels(configuration, diagnostics)
      ignore = configuration.lookup("general.ignore_volume_control")&.value
      ignore = if ignore
                 ConfigurationValues.yes_no(ignore, diagnostics) do
                   "Invalid ignore_volume_control option choice \"#{ignore}\". It should be \"yes\" or \"no\""
                 end
               else
                 false
               end
      maximum = read_maximum_db(configuration)
      default_airplay_volume = read_default_volume(configuration, diagnostics)
      new(ignore_volume_control: ignore, maximum_db: maximum, range_db: 0, profile: :standard,
          hardware_priority: false, default_airplay_volume: default_airplay_volume)
    end

    def self.read_maximum_db(configuration)
      setting = configuration.lookup("general.volume_max_db")
      return nil unless setting

      value = setting.value.to_f
      # The AMD64 reference's conversion returns INT_MIN on non-finite or unrepresentable values.
      return -(2**31) unless value.finite? && value.truncate.between?(-(2**31), 2**31 - 1)

      value.truncate
    end

    def self.read_default_volume(configuration, diagnostics)
      value = configuration.lookup("general.default_airplay_volume")&.value&.to_f || -24.0
      return value if value.between?(-30.0, 0.0)

      diagnostics.warning("The default airplay volume setting must be between -30.0 and 0.0.")
      -24.0
    end

    def with_profile_from(configuration, diagnostics)
      value = configuration.lookup("general.volume_control_profile")&.value || "standard"
      profile = case value.downcase
                when "standard" then :standard
                when "flat" then :flat
                when "dasl_tapered" then :dasl_tapered
                else
                  diagnostics.reject("Invalid volume_control_profile choice \"#{value}\". It should be \"standard\" (default), " \
                                     "\"dasl_tapered\", or \"flat\"")
                end
      priority = configuration.lookup("general.volume_control_combined_hardware_priority")&.value
      hardware_priority = if priority
                            ConfigurationValues.yes_no(priority, diagnostics) do
                              "invalid boolean parameter \"general.volume_control_combined_hardware_priority\" option choice \"#{priority}\". It should be \"yes\" or \"no\""
                            end
                          else
                            false
                          end
      with(profile: profile, hardware_priority: hardware_priority)
    end

    def with_range_from(configuration, diagnostics)
      setting = configuration.lookup("general.volume_range_db")
      return self unless setting

      range = setting.value.truncate
      unless range.between?(30, 150)
        diagnostics.reject("Invalid volume range  #{range} dB. It should be between 30 and 150 dB. Zero means use " \
                           "the mixer's native range. The setting reamins at #{range_db}.")
      end
      with(range_db: range)
    end

    private_class_method :read_maximum_db, :read_default_volume
  end
end
