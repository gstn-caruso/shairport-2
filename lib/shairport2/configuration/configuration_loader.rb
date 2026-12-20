require_relative "configuration_file"
require_relative "configuration_environment"
require_relative "configuration_diagnostics"
require_relative "configuration_validator"
require_relative "network_settings"

module Shairport2
  ReceiverSettings = Data.define(:configuration_path, :configuration_real_path, :network, :diagnostics_log)

  class ConfigurationLoader
    def self.load(options, default_path:, environment: ConfigurationEnvironment.new)
      configuration = ConfigurationFile.load(options, default_path: default_path)
      ConfigurationValidator.validate(configuration)
      diagnostics = ConfigurationDiagnostics.new
      network = NetworkSettings.from(configuration, environment: environment, diagnostics: diagnostics)

      ReceiverSettings.new(configuration_path: configuration.path,
                           configuration_real_path: configuration.real_path,
                           network: network, diagnostics_log: diagnostics.entries)
    end
  end
end
