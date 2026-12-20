require "minitest/autorun"
require "stringio"
require "shairport2/monitoring/runtime_diagnostics"

class RuntimeDiagnosticsTest < Minitest::Test
  Settings = Data.define(:verbosity, :show_elapsed_time, :show_relative_time, :show_file_and_line, :statistics_requested, :log_output_level)

  def test_default_emits_warnings_and_enabled_statistics_and_volume_without_debug_prefix
    output = StringIO.new
    logger = Shairport2::Monitoring::RuntimeDiagnostics.new(settings: Settings.new(0, true, true, true, true, true), stderr: output)
    logger.call(:resend, "debug")
    logger.call(:warning, "bad")
    logger.call(:statistics, "stats row")
    logger.call(:output_level, -5.254)
    logger.call(:fatal, "failure")
    assert_equal "warning: bad\nstats row\nOutput Level set to: -5.25 dB.\nfatal error: failure\n", output.string
  end

  def test_elapsed_and_relative_debug_prefix_with_filtering
    ticks = [0, 1_000_000_000, 3_000_000_000, 4_000_000_000]
    output = StringIO.new
    logger = Shairport2::Monitoring::RuntimeDiagnostics.new(settings: Settings.new(1, true, true, false, false, false), stderr: output,
      clock: -> { ticks.shift })
    logger.call(:reply, "high verbosity only")
    logger.call(:statistics, "disabled")
    logger.call(:event_error, "failure")
    logger.call(:warning, "warn")
    logger.call(:fatal, "fatal")
    assert_equal "         1.000000000         1.000000000 event_error: failure\n" \
                 "         3.000000000         2.000000000 *warning: warn\n" \
                 "         4.000000000         1.000000000 *fatal error: fatal\n", output.string
  end

  def test_file_line_prefix_uses_actual_call_site
    output = StringIO.new
    logger = Shairport2::Monitoring::RuntimeDiagnostics.new(settings: Settings.new(1, false, false, true, false, false), stderr: output)
    expected_line = __LINE__ + 1
    logger.call(:warning, "message")
    assert_match(%r{"[^\"]*runtime_diagnostics_test\.rb:#{expected_line}" \*warning: message}, output.string)
  end
end
