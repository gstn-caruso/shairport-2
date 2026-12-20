require "minitest/autorun"
require "tmpdir"
require "shairport2"

class DiagnosticsSettingsTest < Minitest::Test
  def test_default_diagnostics_and_synchronization_values
    settings = load("")

    assert_equal :vernier, settings.synchronization.interpolation
    assert_equal 0.002, settings.synchronization.drift_tolerance_seconds
    assert_equal 0.050, settings.synchronization.resync_threshold_seconds
    assert_equal 0, settings.diagnostics.verbosity
    refute settings.diagnostics.show_elapsed_time
    assert settings.diagnostics.show_relative_time
    assert settings.diagnostics.show_file_and_line
    refute settings.diagnostics.statistics_requested
    refute settings.diagnostics.log_output_level
    refute settings.diagnostics.disable_resend_requests
    assert_equal 0.0, settings.diagnostics.drop_packet_fraction
    assert_empty settings.diagnostics_log
  end

  def test_interpolation_accepts_case_insensitive_choices_and_rejects_removed_soxr
    %w[BASIC VerNier Auto].each do |choice|
      settings = load("general = { interpolation = \"#{choice}\"; };")
      assert_equal choice.downcase.to_sym, settings.synchronization.interpolation
    end

    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { interpolation = "soxr"; };')
    end
    assert_equal 'soxr is a removed option; use auto, basic or vernier interpolation.', error.message

    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { interpolation = "unknown"; };')
    end
    assert_equal 'Invalid interpolation option choice "unknown". It should be "auto", "basic", "vernier" or "soxr"', error.message
  end

  def test_obsolete_timing_settings_warn_and_second_based_settings_determine_effective_values
    settings = load(<<~CONF)
      general = { drift = 1; resync_threshold = 2; drift_tolerance_in_seconds = 0.004;
                  resync_threshold_in_seconds = 0.1; };
    CONF

    assert_equal 0.004, settings.synchronization.drift_tolerance_seconds
    assert_equal 0.1, settings.synchronization.resync_threshold_seconds
    assert_equal [:notice, :notice], settings.diagnostics_log.map(&:kind)
    assert_equal [
      'The drift setting  is deprecated and ignored. Please use drift_tolerance_in_seconds instead',
      'The resync_threshold setting is deprecated and ignored. Please use resync_threshold_in_seconds instead'
    ], settings.diagnostics_log.map(&:message)
    defaults = load('general = { drift = 0; resync_threshold = 0; };').synchronization
    assert_equal 0.002, defaults.drift_tolerance_seconds
    assert_equal 0.050, defaults.resync_threshold_seconds
  end

  def test_legacy_statistics_accepts_yes_and_no_and_emits_a_deprecation_warning
    { "Yes" => true, "NO" => false }.each do |choice, expected|
      settings = load("general = { statistics = \"#{choice}\"; };")
      assert_equal expected, settings.diagnostics.statistics_requested
      assert_equal ['The "general" "statistics" setting is deprecated. Please use the "diagnostics" "statistics" setting instead.'],
                   settings.diagnostics_log.map(&:message)
    end
    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { statistics = "invalid"; };')
    end
    assert_equal 'invalid boolean parameter "general.statistics" option choice "invalid". It should be "yes" or "no"', error.message
  end

  def test_diagnostic_verbosity_overrides_legacy_setting_with_integer_conversion
    legacy = load('general = { log_verbosity = 2L; };')
    assert_equal 2, legacy.diagnostics.verbosity
    assert_equal ['The "general" "log_verbosity" setting is deprecated. Please use the "diagnostics" "log_verbosity" setting instead.'],
                 legacy.diagnostics_log.map(&:message)
    settings = load('general = { log_verbosity = 2; }; diagnostics = { log_verbosity = 3.9; };')
    assert_equal 3, settings.diagnostics.verbosity

    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { log_verbosity = 4; }; diagnostics = { log_verbosity = 1; };')
    end
    assert_equal 'Invalid log verbosity setting option choice "4". It should be between 0 and 3, inclusive.', error.message
    assert_equal [:warning], error.preceding_diagnostics.map(&:kind)

    error = assert_raises(Shairport2::ConfigurationError) do
      load('diagnostics = { log_verbosity = -1; };')
    end
    assert_equal 'Invalid diagnostics log_verbosity setting option choice "-1". It should be between 0 and 3, inclusive.', error.message
  end

  def test_modern_flags_override_legacy_statistics_and_resolve_case_insensitive_choices
    settings = load(<<~CONF)
      general = { statistics = "yes"; };
      diagnostics = {
        log_show_file_and_line = "no";
        log_show_time_since_startup = "YES";
        log_show_time_since_last_message = "No";
        statistics = "no";
        log_output_level = "yes";
        disable_resend_requests = "YES";
      };
    CONF

    refute settings.diagnostics.show_file_and_line
    assert settings.diagnostics.show_elapsed_time
    refute settings.diagnostics.show_relative_time
    refute settings.diagnostics.statistics_requested
    assert settings.diagnostics.log_output_level
    assert settings.diagnostics.disable_resend_requests
    assert_equal [:warning], settings.diagnostics_log.map(&:kind)
  end

  def test_modern_flags_reject_invalid_choices_with_reference_messages
    %w[log_show_file_and_line log_show_time_since_startup log_show_time_since_last_message statistics].each do |name|
      error = assert_raises(Shairport2::ConfigurationError) { load("diagnostics = { #{name} = \"invalid\"; };") }
      assert_equal "Invalid diagnostics #{name} option choice \"invalid\". It should be \"yes\" or \"no\"", error.message
    end
    error = assert_raises(Shairport2::ConfigurationError) { load('diagnostics = { log_output_level = "invalid"; };') }
    assert_equal 'Invalid diagnostics.log_output_level: expected yes or no', error.message
    error = assert_raises(Shairport2::ConfigurationError) { load('diagnostics = { disable_resend_requests = "invalid"; };') }
    assert_equal 'Invalid diagnostic disable_resend_requests option choice "invalid". It should be "yes" or "no"', error.message
  end

  def test_diagnostic_packet_drop_fraction_preserves_the_reference_limits
    [0, 0.25, 3].each do |fraction|
      settings = load("diagnostics = { drop_this_fraction_of_audio_packets = #{fraction}; };")
      assert_equal fraction.to_f, settings.diagnostics.drop_packet_fraction
    end
    [-0.1, 3.1].each do |fraction|
      error = assert_raises(Shairport2::ConfigurationError) do
        load("diagnostics = { drop_this_fraction_of_audio_packets = #{fraction}; };")
      end
      assert_equal format('Invalid diagnostics drop_this_fraction_of_audio_packets setting "%f". ' \
                          'It should be between 0.0 and 1.0, inclusive.', fraction), error.message
    end
  end

  def test_legacy_log_output_setting_is_ignored_with_warning
    settings = load('diagnostics = { log_output_to = ""; };')

    assert_equal [:warning], settings.diagnostics_log.map(&:kind)
    assert_equal 'the diagnostic "log_output_to" setting is obsolete and is ignored. All logging is to STDERR, which is directed to the system log when shairport-2 is running as a service.',
                 settings.diagnostics_log.first.message
  end

  def test_fatal_diagnostic_validation_preserves_only_earlier_network_and_timing_warnings
    error = assert_raises(Shairport2::ConfigurationError) do
      load(<<~CONF)
        general = { name = ""; statistics = "yes"; drift = 1; interface = "missing"; };
        diagnostics = { log_verbosity = 9; };
      CONF
    end

    assert_equal 'Invalid diagnostics log_verbosity setting option choice "9". It should be between 0 and 3, inclusive.', error.message
    assert_equal [:warning, :warning, :notice], error.preceding_diagnostics.map(&:kind)
    assert_equal [
      'The "general.name" parameter is an empty string and has been ignored.',
      'The "general" "statistics" setting is deprecated. Please use the "diagnostics" "statistics" setting instead.',
      'The drift setting  is deprecated and ignored. Please use drift_tolerance_in_seconds instead'
    ], error.preceding_diagnostics.map(&:message)
  end

  def test_successful_load_keeps_diagnostics_in_reference_order_across_domains
    settings = load(<<~CONF)
      general = { name = ""; statistics = "yes"; drift = 1; log_verbosity = 0; interface = "missing"; regtype = ""; };
      diagnostics = { log_output_to = "obsolete"; };
    CONF

    assert_equal [:warning, :warning, :notice, :warning, :warning, :notice, :warning], settings.diagnostics_log.map(&:kind)
    assert_match(/log_output_to/, settings.diagnostics_log[4].message)
    assert_match(/interface/, settings.diagnostics_log[5].message)
    assert_match(/regtype/, settings.diagnostics_log[6].message)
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
