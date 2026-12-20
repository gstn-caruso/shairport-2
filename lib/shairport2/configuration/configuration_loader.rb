require_relative "configuration_file"
require_relative "configuration_environment"
require_relative "configuration_diagnostics"
require_relative "configuration_validator"
require_relative "network_settings"
require_relative "synchronization_settings"
require_relative "diagnostics_settings"
require_relative "volume_settings"
require_relative "playback_settings"
require_relative "session_settings"
require_relative "configuration_values"
require_relative "output_settings"
require_relative "channel_settings"

module Shairport2
  ReceiverSettings = Data.define(:configuration_path, :configuration_real_path, :network,
                                 :synchronization, :diagnostics, :volume, :playback, :session, :output, :channels,
                                 :diagnostics_log)

  class ConfigurationLoader
    def self.load(options, default_path:, environment: ConfigurationEnvironment.new)
      configuration = ConfigurationFile.load(options, default_path: default_path)
      ConfigurationValidator.validate(configuration)
      diagnostic_log = ConfigurationDiagnostics.new
      network_reader = NetworkSettingsReader.new(configuration, environment: environment, diagnostics: diagnostic_log)
      network_reader.read_connection
      interpolation = SynchronizationSettings.read_interpolation(configuration, diagnostic_log)
      statistics = DiagnosticsSettings.read_legacy_statistics(configuration, diagnostic_log)
      synchronization = SynchronizationSettings.from(configuration, diagnostic_log, interpolation: interpolation)
      diagnostics = DiagnosticsSettings.from(configuration, diagnostic_log, statistics: statistics)
      diagnostic_log.verbosity = diagnostics.verbosity
      volume = VolumeSettings.read_levels(configuration, diagnostic_log)
      volume_hook = ConfigurationValues.non_empty_string(configuration, "general.run_this_when_volume_is_set", diagnostic_log)
      playback = PlaybackSettings.read_mode(configuration, diagnostic_log)
      volume = volume.with_profile_from(configuration, diagnostic_log)
      network_reader.read_discovery
      volume = volume.with_range_from(configuration, diagnostic_log)
      resend = ResendSettings.from(configuration, diagnostic_log)
      network_reader.read_dacp_interval
      playback = playback.with_fixed_latency_from(configuration)
      session = SessionSettings.from(configuration, diagnostic_log, volume_hook: volume_hook, resend: resend)
      output = OutputSettings.from(configuration, diagnostic_log)
      channels = ChannelSettings.from(configuration, diagnostic_log)
      playback.validate_fixed_latency(diagnostic_log)

      ReceiverSettings.new(configuration_path: configuration.path,
                           configuration_real_path: configuration.real_path,
                           network: network_reader.finish, synchronization: synchronization,
                           diagnostics: diagnostics, volume: volume, playback: playback, session: session, output: output,
                           channels: channels,
                           diagnostics_log: diagnostic_log.entries)
    end
  end
end
