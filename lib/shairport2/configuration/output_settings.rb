require_relative "output_buffer_settings"
require_relative "output_capabilities"
require_relative "configuration_values"

module Shairport2
  OutputSettings = Data.define(:buffers, :capabilities, :server, :sink, :application_name, :default_channel_layouts,
                               :sync_master_volume) do
    def self.from(configuration, diagnostics)
      buffers = OutputBufferSettings.from(configuration, diagnostics)
      capabilities = OutputCapabilities.from(configuration, diagnostics)
      server = ConfigurationValues.non_empty_string(configuration, "pulseaudio.server", diagnostics)
      layouts = read_layouts(configuration, diagnostics)
      application = ConfigurationValues.non_empty_string(configuration, "pulseaudio.application_name", diagnostics)
      sink = ConfigurationValues.non_empty_string(configuration, "pulseaudio.sink", diagnostics)
      value = configuration.lookup("pulseaudio.sync_master_volume")&.value || "yes"
      sync = ConfigurationValues.yes_no(value, diagnostics) do
        "invalid boolean parameter \"pulseaudio.sync_master_volume\" option choice \"#{value}\". It should be \"yes\" or \"no\""
      end
      new(buffers: buffers, capabilities: capabilities, server: server, sink: sink, application_name: application,
          default_channel_layouts: layouts, sync_master_volume: sync)
    end

    def self.read_layouts(configuration, diagnostics)
      setting = configuration.lookup("pulseaudio.default_channel_layouts")
      return nil unless setting

      value = ConfigurationValues.non_empty_string(configuration, "pulseaudio.default_channel_layouts", diagnostics)
      # The reference retains the empty layout string even though it records the empty-string warning.
      return setting.value unless value

      if %w[alsa pulseaudio].include?(value.downcase)
        diagnostics.debug(1, "pulseaudio default_channel_layouts setting: \"#{value}\".")
        value
      else
        diagnostics.debug(1, 'Invalid pulseaudio default_channel_layouts setting. Must be "alsa" or "pulseaudio".')
        nil
      end
    end

    private_class_method :read_layouts
  end
end
