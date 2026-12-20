require "minitest/autorun"
require "shairport2/timing/clock_diagnostics"

class ClockDiagnosticsTest < Minitest::Test
  Timing = Shairport2::Timing

  def setup
    @messages = []
    @diagnostics = Timing::ClockDiagnostics.new { |message| @messages << message }
  end

  def observe(time:, sample_time:, offset: 10_000_000, master: 42, start: 0)
    sample = Timing::ClockSample.new(master, sample_time, offset, start)
    @diagnostics.observe(Timing::ClockReading.new(:clock_ok, sample), time)
  end

  def test_old_sample_warning_and_recovery_have_separate_thresholds
    observe(time: 301_000_000_000, sample_time: 1_000_000_000)
    assert_empty @messages
    observe(time: 302_000_000_000, sample_time: 1_000_000_000)
    assert_equal ["The last PTP timing sample is pretty old: 301.000000 seconds."], @messages
    observe(time: 303_000_000_000, sample_time: 1_000_000_000)
    observe(time: 303_000_000_000, sample_time: 301_000_000_000)
    assert_equal 1, @messages.size
    observe(time: 303_000_000_000, sample_time: 302_000_000_000)
    assert_equal "The last PTP timing sample is no longer too old: 1.000000 seconds.", @messages.last
  end

  def test_jitter_is_reported_only_for_same_valid_master_with_large_offset_change
    observe(time: 1_000_000_000, sample_time: 900_000_000)
    observe(time: 1_000_000_000, sample_time: 900_000_000, offset: 13_000_000)
    assert_empty @messages
    observe(time: 1_000_000_000, sample_time: 900_000_000, offset: 16_500_000)
    assert_equal "Clock jitter: 3.500 mS. Time since sample: 100.000 mS. Time since start of mastership: 1.000 seconds.", @messages.last
    observe(time: 2_000_000_000, sample_time: 1_900_000_000, offset: 20_000_000, master: 43)
    observe(time: 2_000_000_000, sample_time: 1_900_000_000, offset: 25_000_000, master: 43, start: 1_900_000_000)
    assert_equal 1, @messages.size
    @diagnostics.reset
    observe(time: 2_000_000_000, sample_time: 1_900_000_000, offset: 25_000_000, master: 43)
    assert_equal 1, @messages.size
  end
end
