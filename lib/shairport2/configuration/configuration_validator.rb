require_relative "configuration_error"

module Shairport2
  class ConfigurationValidator
    REMOVED_SETTINGS = %w[
      alsa jack sndio ao soundio pipewire pipe stdout dummy dsp metadata dbus mpris mqtt
      general.service_type general.output_backend general.mdns_backend general.alac_decoder
      diagnostics.get_plist_metadata sessioncontrol.daemonize_with_pid_file
      sessioncontrol.daemonize_without_pid_file sessioncontrol.daemon_pid_dir
      general.soxr_delay_threshold general.dbus_service_bus general.mpris_service_bus
      diagnostics.retain_cover_art
    ].freeze
    GROUPS = %w[general pulseaudio sessioncontrol diagnostics latencies].freeze
    STRING_SETTINGS = %w[
      diagnostics.disable_resend_requests
      diagnostics.log_output_level
      diagnostics.log_output_to
      diagnostics.log_show_file_and_line
      diagnostics.log_show_time_since_last_message
      diagnostics.log_show_time_since_startup
      diagnostics.statistics
      general.eight_channel_mode
      general.ignore_volume_control
      general.interface
      general.interpolation
      general.mixdown
      general.name
      general.password
      general.playback_mode
      general.regtype
      general.run_this_when_volume_is_set
      general.service_type
      general.six_channel_mode
      general.statistics
      general.volume_control_combined_hardware_priority
      general.volume_control_profile
      pulseaudio.application_name
      pulseaudio.default_channel_layouts
      pulseaudio.server
      pulseaudio.sink
      pulseaudio.sync_master_volume
      sessioncontrol.allow_session_interruption
      sessioncontrol.before_play_begins_returns_output
      sessioncontrol.run_this_after_play_ends
      sessioncontrol.run_this_after_exiting_active_state
      sessioncontrol.run_this_before_play_begins
      sessioncontrol.run_this_before_entering_active_state
      sessioncontrol.run_this_if_an_unfixable_error_is_detected
      sessioncontrol.wait_for_completion
    ].freeze
    NUMERIC_SETTINGS = %w[
      diagnostics.drop_this_fraction_of_audio_packets
      diagnostics.log_verbosity
      general.airplay_device_id
      general.airplay_device_id_offset
      general.audio_backend_buffer_desired_length
      general.audio_backend_buffer_desired_length_in_seconds
      general.audio_backend_buffer_interpolation_threshold_in_seconds
      general.audio_backend_latency_offset
      general.audio_backend_latency_offset_in_seconds
      general.audio_decoded_buffer_desired_length_in_seconds
      general.default_airplay_volume
      general.drift
      general.drift_tolerance_in_seconds
      general.log_verbosity
      general.missing_port_dacp_scan_interval_seconds
      general.port
      general.resend_control_check_interval_time
      general.resend_control_first_check_time
      general.resend_control_last_check_time
      general.resync_threshold
      general.resync_threshold_in_seconds
      general.udp_port_base
      general.udp_port_range
      general.volume_max_db
      general.volume_range_db
      latencies.default
      sessioncontrol.active_state_timeout
      sessioncontrol.session_timeout
    ].freeze
    NUMERIC_TYPES = [:int, :int64, :float].freeze
    INTEGER_SETTINGS = %w[
      general.port general.udp_port_base general.udp_port_range
      general.drift general.resync_threshold general.log_verbosity
      diagnostics.log_verbosity general.volume_range_db latencies.default
      sessioncontrol.session_timeout general.audio_backend_buffer_desired_length
      general.audio_backend_latency_offset
    ].freeze
    INTEGER64_SETTINGS = %w[general.airplay_device_id general.airplay_device_id_offset].freeze
    AUDIO_SETTINGS = %w[
      general.output_format pulseaudio.output_format
      general.output_rate pulseaudio.output_rate
      general.output_channels pulseaudio.output_channels
      general.output_channel_mapping
    ].freeze

    def self.validate(configuration)
      reject_removed_settings(configuration)
      validate_types(configuration, GROUPS, [:group], "a settings group")
      validate_types(configuration, STRING_SETTINGS, [:string], "a string")
      validate_types(configuration, NUMERIC_SETTINGS, NUMERIC_TYPES, "numeric")
      validate_integer_width(configuration, INTEGER_SETTINGS, bits: 32, description: "an integer")
      validate_integer_width(configuration, INTEGER64_SETTINGS, bits: 64, description: "a 64-bit integer")
      validate_types(configuration, ["general.audio_backend_silent_lead_in_time"],
                     [*NUMERIC_TYPES, :string], "numeric or auto")
      validate_audio_types(configuration)
    end

    def self.reject_removed_settings(configuration)
      REMOVED_SETTINGS.each do |path|
        if configuration.lookup(path)
          raise ConfigurationError, "#{path} is a removed option in this AirPlay 2 Linux PulseAudio fork."
        end
      end
    end

    def self.validate_types(configuration, paths, accepted, description)
      paths.each do |path|
        setting = configuration.lookup(path)
        if setting && !accepted.include?(setting.type)
          raise ConfigurationError, "#{path} must be #{description}"
        end
      end
    end

    def self.validate_integer_width(configuration, paths, bits:, description:)
      limit = 2**(bits - 1)
      paths.each do |path|
        setting = configuration.lookup(path)
        next unless setting

        value = setting.value
        unless value.finite? && value.truncate.between?(-limit, limit - 1)
          raise ConfigurationError, "#{path} cannot be represented as #{description}"
        end
      end
    end

    def self.validate_audio_types(configuration)
      AUDIO_SETTINGS.each do |path|
        setting = configuration.lookup(path)
        next unless setting

        accepted = path.end_with?("output_format", "output_channel_mapping") ? [:string] : [:string, :int]
        if [:array, :list].include?(setting.type)
          unless setting.value.all? { |element| accepted.include?(element.type) }
            raise ConfigurationError, "#{path} contains an invalid element type"
          end
        elsif !accepted.include?(setting.type)
          raise ConfigurationError, "#{path} has an invalid setting type"
        end
      end
    end

    private_class_method :reject_removed_settings, :validate_types,
                         :validate_integer_width, :validate_audio_types
  end
end
