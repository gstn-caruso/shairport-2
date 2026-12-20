require "minitest/autorun"
require "tmpdir"
require "shairport2"

class ConfigurationLoaderTest < Minitest::Test
  def test_empty_configuration_uses_default_network_ports
    settings = load("")

    assert_equal 7000, settings.network.port
    assert_equal 6001, settings.network.udp_port_base
    assert_equal 10, settings.network.udp_port_range
  end

  def test_missing_default_file_produces_effective_defaults
    Dir.mktmpdir do |directory|
      path = File.join(directory, "receiver.conf")
      options = Shairport2::StartupOptions.parse([])

      settings = Shairport2::ConfigurationLoader.load(options, default_path: path)

      assert_equal path, settings.configuration_path
      assert_nil settings.configuration_real_path
      assert_equal 7000, settings.network.port
      assert_equal 6001, settings.network.udp_port_base
      assert_equal 10, settings.network.udp_port_range
    end
  end

  def test_configured_network_ports_preserve_libconfig_integer_conversion
    settings = load('general = { port = 7100.9; udp_port_base = 6100L; udp_port_range = 12.8; };')

    assert_equal 7100, settings.network.port
    assert_equal 6100, settings.network.udp_port_base
    assert_equal 12, settings.network.udp_port_range
  end

  def test_zero_rtsp_port_uses_default_and_zero_udp_base_is_preserved
    settings = load('general = { port = 0; udp_port_base = 0; udp_port_range = 3; };')

    assert_equal 7000, settings.network.port
    assert_equal 0, settings.network.udp_port_base
    assert_equal 3, settings.network.udp_port_range
  end

  def test_rtsp_port_rejects_values_outside_unsigned_16_bit_range
    [-1, 65536].each do |port|
      assert_rejected_setting("general.port", port,
                              "Invalid port number  \"#{port}\". It should be between 0 and 65535, default is 7000")
    end
    assert_equal 65535, load('general = { port = 65535; };').network.port
    assert_equal 7000, load('general = { port = -0.9; };').network.port
  end

  def test_udp_ports_preserve_the_reference_boundaries
    [-1, 65536].each do |port|
      assert_rejected_setting("general.udp_port_base", port,
                              "Invalid port number  \"#{port}\". It should be between 0 and 65535, default is 6001")
    end
    [2, 65536].each do |range|
      assert_rejected_setting("general.udp_port_range", range,
                              "Invalid port range  \"#{range}\". It should be between 3 and 65535, default is 10")
    end
    settings = load('general = { udp_port_base = 65535; udp_port_range = 65535; };')
    assert_equal 65535, settings.network.udp_port_base
    assert_equal 65535, settings.network.udp_port_range
  end

  def test_removed_options_are_rejected_before_type_validation
    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { port = "invalid"; }; alsa = {};')
    end

    assert_equal "alsa is a removed option in this AirPlay 2 Linux PulseAudio fork.", error.message
  end

  def test_every_removed_option_is_rejected_even_when_false
    %w[
      alsa jack sndio ao soundio pipewire pipe stdout dummy dsp metadata dbus mpris mqtt
      general.service_type general.output_backend general.mdns_backend general.alac_decoder
      diagnostics.get_plist_metadata sessioncontrol.daemonize_with_pid_file
      sessioncontrol.daemonize_without_pid_file sessioncontrol.daemon_pid_dir
      general.soxr_delay_threshold general.dbus_service_bus general.mpris_service_bus
      diagnostics.retain_cover_art
    ].each do |path|
      assert_rejected_setting(path, "false", "#{path} is a removed option in this AirPlay 2 Linux PulseAudio fork.")
    end
  end

  def test_known_root_settings_require_groups
    %w[general pulseaudio sessioncontrol diagnostics latencies].each do |group|
      assert_rejected_setting(group, '"receiver"', "#{group} must be a settings group")
    end
  end

  def test_known_string_settings_require_strings
    %w[
      diagnostics.disable_resend_requests diagnostics.log_output_level diagnostics.log_output_to
      diagnostics.log_show_file_and_line diagnostics.log_show_time_since_last_message
      diagnostics.log_show_time_since_startup diagnostics.statistics general.eight_channel_mode
      general.ignore_volume_control general.interface general.interpolation general.mixdown
      general.name general.password general.playback_mode general.regtype
      general.run_this_when_volume_is_set general.six_channel_mode general.statistics
      general.volume_control_combined_hardware_priority general.volume_control_profile
      pulseaudio.application_name pulseaudio.default_channel_layouts pulseaudio.server
      pulseaudio.sink pulseaudio.sync_master_volume sessioncontrol.allow_session_interruption
      sessioncontrol.before_play_begins_returns_output sessioncontrol.run_this_after_play_ends
      sessioncontrol.run_this_after_exiting_active_state sessioncontrol.run_this_before_play_begins
      sessioncontrol.run_this_before_entering_active_state
      sessioncontrol.run_this_if_an_unfixable_error_is_detected sessioncontrol.wait_for_completion
    ].each do |path|
      assert_rejected_setting(path, 10, "#{path} must be a string")
    end
  end

  def test_numeric_settings_reject_boolean_values
    %w[
      diagnostics.drop_this_fraction_of_audio_packets diagnostics.log_verbosity
      general.airplay_device_id general.airplay_device_id_offset
      general.audio_backend_buffer_desired_length general.audio_backend_buffer_desired_length_in_seconds
      general.audio_backend_buffer_interpolation_threshold_in_seconds
      general.audio_backend_latency_offset general.audio_backend_latency_offset_in_seconds
      general.audio_decoded_buffer_desired_length_in_seconds general.default_airplay_volume
      general.drift general.drift_tolerance_in_seconds general.log_verbosity
      general.missing_port_dacp_scan_interval_seconds general.port
      general.resend_control_check_interval_time general.resend_control_first_check_time
      general.resend_control_last_check_time general.resync_threshold general.resync_threshold_in_seconds
      general.udp_port_base general.udp_port_range general.volume_max_db general.volume_range_db
      latencies.default sessioncontrol.active_state_timeout sessioncontrol.session_timeout
    ].each do |path|
      assert_rejected_setting(path, "true", "#{path} must be numeric")
    end
  end

  def test_integer_settings_reject_values_outside_the_native_width
    %w[
      general.port general.udp_port_base general.udp_port_range general.drift
      general.resync_threshold general.log_verbosity diagnostics.log_verbosity
      general.volume_range_db latencies.default sessioncontrol.session_timeout
      general.audio_backend_buffer_desired_length general.audio_backend_latency_offset
    ].each do |path|
      ["2147483648L", "-2147483649L", "1.0e40"].each do |value|
        assert_rejected_setting(path, value, "#{path} cannot be represented as an integer")
      end
    end
  end

  def test_device_identifier_settings_require_signed_64_bit_values
    %w[general.airplay_device_id general.airplay_device_id_offset].each do |path|
      ["9223372036854775808.0", "-1.0e30"].each do |value|
        assert_rejected_setting(path, value, "#{path} cannot be represented as a 64-bit integer")
      end
    end
    assert_equal 7000, load('general = { airplay_device_id = 9223372036854775807L; };').network.port
    assert_equal 7000, load('general = { airplay_device_id_offset = -9223372036854775808L; };').network.port
  end

  def test_silent_lead_in_accepts_only_numeric_or_string_types
    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { audio_backend_silent_lead_in_time = false; };')
    end

    assert_equal "general.audio_backend_silent_lead_in_time must be numeric or auto", error.message
    assert_equal 7000, load('general = { audio_backend_silent_lead_in_time = "auto"; };').network.port
    assert_equal 7000, load('general = { audio_backend_silent_lead_in_time = 0.5; };').network.port
  end

  def test_channel_mapping_rejects_invalid_list_elements
    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { output_channel_mapping = ("FL", 1); };')
    end

    assert_equal "general.output_channel_mapping contains an invalid element type", error.message
  end

  def test_output_settings_distinguish_scalar_and_aggregate_types
    %w[general.output_format pulseaudio.output_format general.output_channel_mapping].each do |path|
      assert_rejected_setting(path, 1, "#{path} has an invalid setting type")
      assert_rejected_setting(path, "[1, 2]", "#{path} contains an invalid element type")
    end
    %w[general.output_rate pulseaudio.output_rate general.output_channels pulseaudio.output_channels].each do |path|
      assert_rejected_setting(path, "1L", "#{path} has an invalid setting type")
      assert_rejected_setting(path, '("auto", 1L)', "#{path} contains an invalid element type")
    end
    assert_equal 7000, load('pulseaudio = { output_rate = (44100, 48000); output_channels = 2; };').network.port
    assert_equal 7000, load('general = { output_format = ["S16_LE", "S32_LE"]; };').network.port
  end

  def test_structural_validation_preserves_reference_error_order
    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { port = "wrong"; name = false; }; latencies = true;')
    end
    assert_equal "latencies must be a settings group", error.message

    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { port = "wrong"; name = false; };')
    end
    assert_equal "general.name must be a string", error.message

    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { port = -1; }; pulseaudio = { output_rate = true; };')
    end
    assert_equal "pulseaudio.output_rate has an invalid setting type", error.message
  end

  def test_unknown_settings_are_ignored
    settings = load('custom = { enabled = true; }; general = { experiment = 3; port = 7100; };')

    assert_equal 7100, settings.network.port
  end

  private

  def assert_rejected_setting(path, value, expected_message)
    group, name = path.split(".", 2)
    contents = name ? "#{group} = { #{name} = #{value}; };" : "#{group} = #{value};"
    error = assert_raises(Shairport2::ConfigurationError, contents) { load(contents) }
    assert_equal expected_message, error.message, contents
  end

  def load(contents)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "receiver.conf")
      File.write(path, contents)
      options = Shairport2::StartupOptions.parse(["--check-config", "--config", path])
      Shairport2::ConfigurationLoader.load(options, default_path: "unused.conf")
    end
  end
end
