module Shairport2
  SynchronizationSettings = Data.define(:interpolation, :drift_tolerance_seconds, :resync_threshold_seconds) do
    def self.read_interpolation(configuration, diagnostics)
      value = configuration.lookup("general.interpolation")&.value || "vernier"
      case value.downcase
      when "basic" then :basic
      when "vernier" then :vernier
      when "auto" then :auto
      when "soxr"
        diagnostics.reject("soxr is a removed option; use auto, basic or vernier interpolation.")
      else
        diagnostics.reject("Invalid interpolation option choice \"#{value}\". It should be \"auto\", \"basic\", " \
                           "\"vernier\" or \"soxr\"")
      end
    end

    def self.from(configuration, diagnostics, interpolation:)
      if configuration.lookup("general.drift")
        diagnostics.notice("The drift setting  is deprecated and ignored. Please use drift_tolerance_in_seconds instead")
      end
      if configuration.lookup("general.resync_threshold")
        diagnostics.notice("The resync_threshold setting is deprecated and ignored. Please use resync_threshold_in_seconds instead")
      end
      drift = configuration.lookup("general.drift_tolerance_in_seconds")&.value&.to_f || 0.002
      resync = configuration.lookup("general.resync_threshold_in_seconds")&.value&.to_f || 0.050
      new(interpolation: interpolation, drift_tolerance_seconds: drift, resync_threshold_seconds: resync)
    end
  end
end
