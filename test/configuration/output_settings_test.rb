require "minitest/autorun"
require "tmpdir"
require "shairport2"

class OutputSettingsTest < Minitest::Test
  def test_default_output_buffer_and_pulseaudio_values
    output = load("").output

    assert_equal 0.35, output.buffers.backend_buffer_seconds
    assert_equal 0.75, output.buffers.decoded_buffer_seconds
    assert_equal 0.02, output.buffers.interpolation_threshold_seconds
    assert_equal 0.0, output.buffers.latency_offset_seconds
    assert_nil output.buffers.silent_lead_in_seconds
    assert_nil output.server
    assert_nil output.sink
    assert_nil output.application_name
    assert_nil output.default_channel_layouts
    assert output.sync_master_volume
    assert_equal [:s8, :u8, :s16_le, :s16_be, :s24_le, :s24_be, :s24_3le, :s24_3be, :s32_le, :s32_be], output.capabilities.formats
    assert_equal [5512, 8000, 11025, 16000, 22050, 32000, 44100, 48000, 64000, 88200, 96000, 176400, 192000, 352800, 384000], output.capabilities.sample_rates
    assert_equal (1..31).to_a, output.capabilities.channel_counts
  end

  def test_buffer_settings_use_seconds_and_ignore_deprecated_units
    settings = load(<<~CONF)
      general = {
        audio_backend_buffer_desired_length = 123;
        audio_backend_buffer_desired_length_in_seconds = 0.4;
        audio_decoded_buffer_desired_length_in_seconds = 0.9;
        audio_backend_buffer_interpolation_threshold_in_seconds = 0.1;
        audio_backend_latency_offset = 256;
        audio_backend_latency_offset_in_seconds = -0.02;
        audio_backend_silent_lead_in_time = 0.5;
      };
    CONF
    buffers = settings.output.buffers
    assert_equal 0.4, buffers.backend_buffer_seconds
    assert_equal 0.9, buffers.decoded_buffer_seconds
    assert_equal 0.1, buffers.interpolation_threshold_seconds
    assert_equal(-0.02, buffers.latency_offset_seconds)
    assert_equal 0.5, buffers.silent_lead_in_seconds
    assert_equal [:notice, :notice], settings.diagnostics_log.map(&:kind)
    assert_equal [
      "The setting general.audio_backend_buffer_desired_length is no longer supported. Please use general.audio_backend_buffer_desired_length_in_seconds instead.",
      "The setting general.audio_backend_latency_offset is no longer supported. Please use general.audio_backend_latency_offset_in_seconds instead."
    ], settings.diagnostics_log.map(&:message)
  end

  def test_invalid_buffer_lengths_and_interpolation_thresholds_are_rejected
    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { audio_backend_buffer_desired_length_in_seconds = -1; };')
    end
    assert_equal 'Invalid audio_backend_buffer_desired_length_in_seconds value: "-1.000000". It should be 0.0 or greater. The default is 0.350 seconds', error.message
    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { audio_decoded_buffer_desired_length_in_seconds = -1; };')
    end
    assert_equal 'Invalid audio_decoded_buffer_desired_length_in_seconds value: "-1.000000". It should be 0.0 or greater. The default is 0.750 seconds', error.message
    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { audio_backend_buffer_desired_length_in_seconds = 0.25; audio_backend_buffer_interpolation_threshold_in_seconds = 0.3; };')
    end
    assert_equal 'Invalid audio_backend_buffer_interpolation_threshold_in_seconds value: "0.300000". It should be between 0 and audio_backend_buffer_desired_length_in_seconds of 0.250, default is 0.020 seconds', error.message
  end

  def test_silent_lead_in_preserves_auto_and_numeric_limits
    assert_nil load('general = { audio_backend_silent_lead_in_time = "AUTO"; };').output.buffers.silent_lead_in_seconds
    [0, 4].each do |seconds|
      assert_equal seconds.to_f, load("general = { audio_backend_silent_lead_in_time = #{seconds}; };").output.buffers.silent_lead_in_seconds
    end
    settings = load('general = { audio_backend_silent_lead_in_time = "1"; };')
    assert_nil settings.output.buffers.silent_lead_in_seconds
    assert_equal ['Invalid audio_backend_silent_lead_in_time "1". It should be "auto" or the lead-in time in seconds. It remains set to "auto". Note: numbers should not be placed in quotes.'], settings.diagnostics_log.map(&:message)
    settings = load('general = { audio_backend_silent_lead_in_time = 4.1; };')
    assert_nil settings.output.buffers.silent_lead_in_seconds
    assert_equal ['Invalid audio_backend_silent_lead_in_time "4.100000". It must be between 0.0 and 4.0 seconds. Omit the setting to use the automatic value. The setting remains at "auto".'], settings.diagnostics_log.map(&:message)
  end

  def test_pulseaudio_server_sink_application_layout_and_master_volume_settings
    settings = load(<<~CONF)
      diagnostics = { log_verbosity = 1; };
      pulseaudio = { server = "native-server"; sink = "native-sink"; application_name = "Receiver";
                     default_channel_layouts = "ALSA"; sync_master_volume = "no"; };
    CONF

    assert_equal "native-server", settings.output.server
    assert_equal "native-sink", settings.output.sink
    assert_equal "Receiver", settings.output.application_name
    assert_equal "ALSA", settings.output.default_channel_layouts
    refute settings.output.sync_master_volume
    assert_equal [:debug], settings.diagnostics_log.map(&:kind)
    assert_equal ['pulseaudio default_channel_layouts setting: "ALSA".'], settings.diagnostics_log.map(&:message)
    assert load('pulseaudio = { sync_master_volume = "yes"; };').output.sync_master_volume
  end

  def test_invalid_or_empty_pulseaudio_values_preserve_reference_diagnostics
    settings = load('diagnostics = { log_verbosity = 1; }; pulseaudio = { server = ""; default_channel_layouts = "bad"; application_name = ""; sink = ""; };')
    assert_nil settings.output.server
    assert_nil settings.output.sink
    assert_nil settings.output.application_name
    assert_nil settings.output.default_channel_layouts
    assert_equal [:warning, :debug, :warning, :warning], settings.diagnostics_log.map(&:kind)
    assert_equal [
      'The "pulseaudio.server" parameter is an empty string and has been ignored.',
      'Invalid pulseaudio default_channel_layouts setting. Must be "alsa" or "pulseaudio".',
      'The "pulseaudio.application_name" parameter is an empty string and has been ignored.',
      'The "pulseaudio.sink" parameter is an empty string and has been ignored.'
    ], settings.diagnostics_log.map(&:message)
    assert_equal "", load('pulseaudio = { default_channel_layouts = ""; };').output.default_channel_layouts
    error = assert_raises(Shairport2::ConfigurationError) { load('pulseaudio = { sync_master_volume = "bad"; };') }
    assert_equal 'invalid boolean parameter "pulseaudio.sync_master_volume" option choice "bad". It should be "yes" or "no"', error.message
  end

  def test_output_format_aliases_select_native_formats_in_reference_order
    settings = load('general = { output_format = "S8"; }; pulseaudio = { output_format = ("S16", "S24_3BE", "S32_LE", "S16_LE"); };')

    assert_equal [:s16_le, :s16_be, :s24_3be, :s32_le], settings.output.capabilities.formats
    assert_equal [:s24_le, :s24_be, :s24_3le, :s24_3be], load('pulseaudio = { output_format = "S24"; };').output.capabilities.formats
    assert_equal [:s32_le, :s32_be], load('pulseaudio = { output_format = "S32"; };').output.capabilities.formats
  end

  def test_invalid_formats_warn_and_fall_back_to_all_formats
    settings = load('pulseaudio = { output_format = ("auto", "bad"); };')
    assert_equal load("").output.capabilities.formats, settings.output.capabilities.formats
    assert_equal [
      'in the "output_format" setting in the "pulseaudio" section of the configuration file, multiple formats, including "auto", are specified, but "auto" includes all formats anyway...',
      'in the "output_format" setting in the "pulseaudio" section of the configuration file, an invalid format: "bad" has been detected.'
    ], settings.diagnostics_log.map(&:message)
    assert_equal load("").output.capabilities.formats, load('pulseaudio = { output_format = "bad"; };').output.capabilities.formats
  end

  def test_valid_rates_and_channel_counts_are_ordered_and_deduplicated
    settings = load('pulseaudio = { output_rate = (48000, 44100, 48000); output_channels = [8, 2, 8]; };')

    assert_equal [44100, 48000], settings.output.capabilities.sample_rates
    assert_equal [2, 8], settings.output.capabilities.channel_counts
    settings = load('pulseaudio = { output_rate = 96000; output_channels = 6; };')
    assert_equal [96000], settings.output.capabilities.sample_rates
    assert_equal [6], settings.output.capabilities.channel_counts
  end

  def test_invalid_rate_and_channel_choices_preserve_warnings_and_fallbacks
    settings = load('pulseaudio = { output_rate = (44100, 9999); output_channels = (2, 0, 32); };')
    assert_equal [44100], settings.output.capabilities.sample_rates
    assert_equal [2], settings.output.capabilities.channel_counts
    assert_equal [
      'In the "output_rate" setting in the "pulseaudio" section of the configuration file, an invalid rate: 9999 has been detected.',
      'in the "output_channels" setting in the "pulseaudio" section of the configuration file, an invalid channel count: 0 has been detected.',
      'in the "output_channels" setting in the "pulseaudio" section of the configuration file, an invalid channel count: 32 has been detected.'
    ], settings.diagnostics_log.map(&:message)

    settings = load('diagnostics = { log_verbosity = 1; }; pulseaudio = { output_rate = (44100, "48000", "auto"); output_channels = (2, "8"); };')
    assert_equal load("").output.capabilities.sample_rates, settings.output.capabilities.sample_rates
    assert_equal load("").output.capabilities.channel_counts, settings.output.capabilities.channel_counts
    assert_equal [:warning, :debug], settings.diagnostics_log.map(&:kind)
    assert_equal [
      'in the "output_rate" setting in the "pulseaudio" section of the configuration file, an error has been detected at argument 3. (Note that numbers must not be enclosed in quotes.)',
      'in the "output_channels" setting in the "pulseaudio" section of the configuration file, an error has been detected at argument 2.'
    ], settings.diagnostics_log.map(&:message)
  end

  def test_empty_output_lists_preserve_distinct_reference_argument_indices
    settings = load('diagnostics = { log_verbosity = 1; }; pulseaudio = { output_format = (); output_rate = (); output_channels = (); };')

    assert_equal [
      'in the "output_format" setting in the "pulseaudio" section of the configuration file, an error has been detected at argument 1.',
      'in the "output_rate" setting in the "pulseaudio" section of the configuration file, an error has been detected at argument 0. (Note that numbers must not be enclosed in quotes.)',
      'in the "output_channels" setting in the "pulseaudio" section of the configuration file, an error has been detected at argument 0.'
    ], settings.diagnostics_log.map(&:message)
  end

  private

  def load(contents)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "receiver.conf")
      File.write(path, contents)
      options = Shairport2::StartupOptions.parse(["--check-config", "--config", path])
      Shairport2::ConfigurationLoader.load(options, default_path: "unused.conf")
    end
  end
end
