require_relative "configuration_values"

module Shairport2
  DiagnosticsSettings = Data.define(:verbosity, :show_elapsed_time, :show_relative_time,
                                    :show_file_and_line, :statistics_requested, :log_output_level,
                                    :disable_resend_requests, :drop_packet_fraction) do
    def self.read_legacy_statistics(configuration, diagnostics)
      value = configuration.lookup("general.statistics")&.value
      return false unless value

      statistics = ConfigurationValues.yes_no(value, diagnostics) do
        "invalid boolean parameter \"general.statistics\" option choice \"#{value}\". It should be \"yes\" or \"no\""
      end
      diagnostics.warning('The "general" "statistics" setting is deprecated. Please use the "diagnostics" "statistics" setting instead.')
      statistics
    end

    def self.from(configuration, diagnostics, statistics:)
      verbosity = read_verbosity(configuration, diagnostics)
      file_and_line = read_flag(configuration, diagnostics, "log_show_file_and_line", default: true)
      elapsed_time = read_flag(configuration, diagnostics, "log_show_time_since_startup", default: false)
      relative_time = read_flag(configuration, diagnostics, "log_show_time_since_last_message", default: true)
      statistics = read_flag(configuration, diagnostics, "statistics", default: statistics)
      output_level = read_flag(configuration, diagnostics, "log_output_level", default: false,
                               error_message: "Invalid diagnostics.log_output_level: expected yes or no")
      disable_resend = read_flag(configuration, diagnostics, "disable_resend_requests", default: false,
                                 description: "Invalid diagnostic disable_resend_requests option choice")
      drop_fraction = read_drop_fraction(configuration, diagnostics)
      if configuration.lookup("diagnostics.log_output_to")
        diagnostics.warning('the diagnostic "log_output_to" setting is obsolete and is ignored. All logging is to STDERR, which is directed to the system log when shairport-2 is running as a service.')
      end
      new(verbosity: verbosity, show_elapsed_time: elapsed_time, show_relative_time: relative_time,
          show_file_and_line: file_and_line, statistics_requested: statistics,
          log_output_level: output_level, disable_resend_requests: disable_resend,
          drop_packet_fraction: drop_fraction)
    end

    def self.read_flag(configuration, diagnostics, name, default:,
                       description: "Invalid diagnostics #{name} option choice", error_message: nil)
      value = configuration.lookup("diagnostics.#{name}")&.value
      return default unless value

      ConfigurationValues.yes_no(value, diagnostics) do
        error_message || "#{description} \"#{value}\". It should be \"yes\" or \"no\""
      end
    end

    def self.read_verbosity(configuration, diagnostics)
      verbosity = 0
      legacy = configuration.lookup("general.log_verbosity")&.value&.truncate
      if legacy
        diagnostics.warning('The "general" "log_verbosity" setting is deprecated. Please use the "diagnostics" "log_verbosity" setting instead.')
        verbosity = validate_verbosity(legacy, "log verbosity", diagnostics)
      end
      modern = configuration.lookup("diagnostics.log_verbosity")&.value&.truncate
      verbosity = validate_verbosity(modern, "diagnostics log_verbosity", diagnostics) if modern
      verbosity
    end

    def self.validate_verbosity(value, name, diagnostics)
      return value if value.between?(0, 3)

      diagnostics.reject("Invalid #{name} setting option choice \"#{value}\". It should be between 0 and 3, inclusive.")
    end

    def self.read_drop_fraction(configuration, diagnostics)
      value = configuration.lookup("diagnostics.drop_this_fraction_of_audio_packets")&.value&.to_f || 0.0
      # The reference accepts up to 3.0 even though its error message describes a 1.0 upper limit.
      return value if value.between?(0.0, 3.0)

      diagnostics.reject("Invalid diagnostics drop_this_fraction_of_audio_packets setting \"#{format('%f', value).downcase}\". " \
                         "It should be between 0.0 and 1.0, inclusive.")
    end

    private_class_method :read_flag, :read_verbosity, :validate_verbosity, :read_drop_fraction
  end
end
