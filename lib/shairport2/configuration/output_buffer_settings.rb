module Shairport2
  OutputBufferSettings = Data.define(:backend_buffer_seconds, :decoded_buffer_seconds,
                                     :interpolation_threshold_seconds, :latency_offset_seconds,
                                     :silent_lead_in_seconds) do
    def self.from(configuration, diagnostics)
      if configuration.lookup("general.audio_backend_buffer_desired_length")
        diagnostics.notice("The setting general.audio_backend_buffer_desired_length is no longer supported. " \
                           "Please use general.audio_backend_buffer_desired_length_in_seconds instead.")
      end
      backend = buffer_length(configuration, "audio_backend_buffer_desired_length_in_seconds", diagnostics, default: 0.35)
      decoded = buffer_length(configuration, "audio_decoded_buffer_desired_length_in_seconds", diagnostics, default: 0.75)
      threshold = interpolation_threshold(configuration, diagnostics, backend)
      if configuration.lookup("general.audio_backend_latency_offset")
        diagnostics.notice("The setting general.audio_backend_latency_offset is no longer supported. " \
                           "Please use general.audio_backend_latency_offset_in_seconds instead.")
      end
      offset = configuration.lookup("general.audio_backend_latency_offset_in_seconds")&.value&.to_f || 0.0
      lead_in = silent_lead_in(configuration, diagnostics)
      new(backend_buffer_seconds: backend, decoded_buffer_seconds: decoded,
          interpolation_threshold_seconds: threshold, latency_offset_seconds: offset,
          silent_lead_in_seconds: lead_in)
    end

    def self.buffer_length(configuration, name, diagnostics, default:)
      value = configuration.lookup("general.#{name}")&.value&.to_f || default
      if value < 0
        diagnostics.reject("Invalid #{name} value: \"#{format('%f', value).downcase}\". It should be 0.0 or greater. " \
                           "The default is #{format('%.3f', default)} seconds")
      end
      value
    end

    def self.interpolation_threshold(configuration, diagnostics, backend)
      default = 0.02
      setting = configuration.lookup("general.audio_backend_buffer_interpolation_threshold_in_seconds")
      return default unless setting

      value = setting.value.to_f
      if value < 0 || value > backend
        diagnostics.reject("Invalid audio_backend_buffer_interpolation_threshold_in_seconds value: \"#{format('%f', value).downcase}\". " \
                           "It should be between 0 and audio_backend_buffer_desired_length_in_seconds of #{format('%.3f', backend).downcase}, " \
                           "default is #{format('%.3f', default)} seconds")
      end
      value
    end

    def self.silent_lead_in(configuration, diagnostics)
      setting = configuration.lookup("general.audio_backend_silent_lead_in_time")
      return nil unless setting

      if setting.type == :string
        unless setting.value.casecmp?("auto")
          diagnostics.warning("Invalid audio_backend_silent_lead_in_time \"#{setting.value}\". It should be \"auto\" or the " \
                              "lead-in time in seconds. It remains set to \"auto\". Note: numbers should not be placed in quotes.")
        end
        return nil
      end

      value = setting.value.to_f
      if value < 0.0 || value > 4.0
        diagnostics.warning("Invalid audio_backend_silent_lead_in_time \"#{format('%f', value).downcase}\". It " \
                            "must be between 0.0 and 4.0 seconds. Omit the setting to use the automatic value. " \
                            "The setting remains at \"auto\".")
        return nil
      end
      value
    end

    private_class_method :buffer_length, :interpolation_threshold, :silent_lead_in
  end
end
