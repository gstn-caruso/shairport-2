require "minitest/autorun"
require "tmpdir"
require "shairport2"

class SessionSettingsTest < Minitest::Test
  def test_default_session_hooks_resend_and_latency_values
    settings = load("")
    session = settings.session

    assert_equal 10.0, session.active_state_timeout_seconds
    refute session.allow_session_interruption
    assert_equal 60, session.timeout_seconds
    refute session.timeout_disabled
    assert_equal 0.10, session.resend.first_check_seconds
    assert_equal 0.25, session.resend.check_interval_seconds
    assert_equal 0.10, session.resend.last_check_seconds
    assert_nil session.hooks.before_play
    assert_nil session.hooks.after_play
    assert_nil session.hooks.before_active
    assert_nil session.hooks.after_active
    assert_nil session.hooks.volume_change
    assert_nil session.hooks.unfixable_error
    refute session.hooks.wait_for_completion
    refute session.hooks.start_returns_output
    assert_equal 0, settings.playback.fixed_latency_frames
    assert_equal 11025, settings.playback.fixed_latency_offset_frames
    assert_equal 220, settings.playback.buffer_start_fill_packets
    assert_equal 125, settings.playback.minimum_free_buffer_headroom_packets
  end

  def test_resend_intervals_accept_reference_limits_and_warn_for_invalid_values
    resend = load(<<~CONF).session.resend
      general = { resend_control_first_check_time = 0; resend_control_check_interval_time = 1.25;
                  resend_control_last_check_time = 3; };
    CONF
    assert_equal 0.0, resend.first_check_seconds
    assert_equal 1.25, resend.check_interval_seconds
    assert_equal 3.0, resend.last_check_seconds

    settings = load(<<~CONF)
      general = { resend_control_first_check_time = -1; resend_control_check_interval_time = 4;
                  resend_control_last_check_time = -2; };
    CONF
    assert_equal 0.10, settings.session.resend.first_check_seconds
    assert_equal 0.25, settings.session.resend.check_interval_seconds
    assert_equal 0.10, settings.session.resend.last_check_seconds
    assert_equal [:warning, :warning, :warning], settings.diagnostics_log.map(&:kind)
    assert_equal [
      'Invalid general resend_control_first_check_time setting "-1.000000". It should be between 0.0 and 3.0, inclusive. The setting remains at 0.100000 seconds.',
      'Invalid general resend_control_check_interval_time setting "4.000000". It should be between 0.0 and 3.0, inclusive. The setting remains at 0.250000 seconds.',
      'Invalid general resend_control_last_check_time setting "-2.000000". It should be between 0.0 and 3.0, inclusive. The setting remains at 0.100000 seconds.'
    ], settings.diagnostics_log.map(&:message)
  end

  def test_session_options_and_all_command_hooks_retain_configured_values
    session = load(<<~CONF).session
      general = { run_this_when_volume_is_set = "volume-hook"; };
      sessioncontrol = {
        run_this_before_play_begins = "before-play";
        run_this_after_play_ends = "after-play";
        run_this_before_entering_active_state = "before-active";
        run_this_after_exiting_active_state = "after-active";
        run_this_if_an_unfixable_error_is_detected = "unfixable";
        wait_for_completion = "yes";
        before_play_begins_returns_output = "YES";
        active_state_timeout = 5.5;
        allow_session_interruption = "Yes";
        session_timeout = 120.9;
      };
    CONF
    assert_equal 5.5, session.active_state_timeout_seconds
    assert session.allow_session_interruption
    assert_equal 120, session.timeout_seconds
    refute session.timeout_disabled
    assert_equal "before-play", session.hooks.before_play
    assert_equal "after-play", session.hooks.after_play
    assert_equal "before-active", session.hooks.before_active
    assert_equal "after-active", session.hooks.after_active
    assert_equal "volume-hook", session.hooks.volume_change
    assert_equal "unfixable", session.hooks.unfixable_error
    assert session.hooks.wait_for_completion
    assert session.hooks.start_returns_output
  end

  def test_zero_session_timeout_disables_checks_and_short_timeout_warns
    settings = load('sessioncontrol = { session_timeout = 0; active_state_timeout = 0; };')
    assert settings.session.timeout_disabled
    assert_equal 60, settings.session.timeout_seconds
    assert_equal 0.0, settings.session.active_state_timeout_seconds
    assert_empty settings.diagnostics_log
    settings = load('sessioncontrol = { session_timeout = 59; active_state_timeout = -1; };')
    refute settings.session.timeout_disabled
    assert_equal 60, settings.session.timeout_seconds
    assert_equal 10.0, settings.session.active_state_timeout_seconds
    assert_equal [
      'Invalid value "-1.000000" for "active_state_timeout". It must be positive. The default of 10.000000 will be used instead.',
      'Invalid value "59" for "session_timeout". It must be 0 (i.e. no timeout) or at least 60. The default of 60 will be used instead.'
    ], settings.diagnostics_log.map(&:message)
  end

  def test_invalid_hook_flags_and_empty_commands_retain_preceding_warnings
    settings = load('general = { run_this_when_volume_is_set = ""; }; sessioncontrol = { run_this_before_play_begins = ""; wait_for_completion = "bad"; };')
    assert_nil settings.session.hooks.volume_change
    assert_nil settings.session.hooks.before_play
    refute settings.session.hooks.wait_for_completion
    assert_equal [
      'The "general.run_this_when_volume_is_set" parameter is an empty string and has been ignored.',
      'The "sessioncontrol.run_this_before_play_begins" parameter is an empty string and has been ignored.',
      'Invalid "wait_for_completion" option choice "bad". It should be "yes" or "no". It is set to "no".'
    ], settings.diagnostics_log.map(&:message)

    error = assert_raises(Shairport2::ConfigurationError) do
      load('sessioncontrol = { wait_for_completion = "bad"; before_play_begins_returns_output = "bad"; };')
    end
    assert_equal 'Invalid "before_play_begins_returns_output" option choice "bad". It should be "yes" or "no"', error.message
    assert_equal [:warning], error.preceding_diagnostics.map(&:kind)
    error = assert_raises(Shairport2::ConfigurationError) do
      load('sessioncontrol = { allow_session_interruption = "bad"; };')
    end
    assert_equal 'Invalid "allow_interruption" option choice "bad". It should be "yes" or "no"', error.message
  end

  def test_fixed_latency_truncates_and_preserves_reference_bounds
    { "0" => 0, "4410" => 4410, "338398" => 338398, "4410.9" => 4410 }.each do |value, frames|
      assert_equal frames, load("latencies = { default = #{value}; };").playback.fixed_latency_frames
    end
    %w[1 4409 338399 -1].each do |value|
      error = assert_raises(Shairport2::ConfigurationError) do
        load("latencies = { default = #{value}; }; sessioncontrol = { session_timeout = 1; };")
      end
      assert_equal 'An out-of-range fixed latency has been specified. It must be between 4410 and 338398 (at 44100 frames per second).', error.message
      assert_equal [:warning], error.preceding_diagnostics.map(&:kind)
    end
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
