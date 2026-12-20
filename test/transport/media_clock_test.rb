require "minitest/autorun"
require "shairport2/transport/media_clock"
require "shairport2/timing/shared_rtp_timing_settings"

class MediaClockTest < Minitest::Test
  Timing = Shairport2::Timing
  Source = Struct.new(:reading, :reads) do
    def read
      self.reads += 1
      reading
    end
  end

  def setup
    @now = 302_000_000_000
    @source = Source.new(Timing::ClockReading.new(:clock_no_master, nil), 0)
    @diagnostics = []
    @clock = Shairport2::Transport::MediaClock.new(source: @source, shared_timing: Timing::SharedRtpTimingSettings.new(0),
      sample_rate: -> { 44100 }, now: -> { @now }, connection_id: 7, diagnostic: ->(*entry) { @diagnostics << entry })
  end

  def test_unanchored_clock_does_not_sample_sources_then_reports_old_clock_recovery_and_jitter
    refute @clock.ready?
    assert_nil @clock.schedule(1000)
    assert_equal 0, @source.reads
    @clock.set_anchor(clock_id: 42, timestamp: 1000, time_ns: @now + 10_000_000)
    sample(local_time: 1_000_000_000, offset: 10_000_000)
    assert_equal @now, @clock.schedule(1000)
    assert_includes @diagnostics, [:clock_diagnostic, "The last PTP timing sample is pretty old: 301.000000 seconds."]
    assert_includes @diagnostics, [:clock_status, "Connection 7: NQPTP master clock 2a."]
    sample(local_time: @now - 1_000_000_000, offset: 14_000_000)
    assert_equal @now - 4_000_000, @clock.schedule(1000)
    assert_includes @diagnostics, [:clock_diagnostic, "The last PTP timing sample is no longer too old: 1.000000 seconds."]
    assert @diagnostics.any? { |kind, detail| kind == :clock_diagnostic && detail.start_with?("Clock jitter: 4.000 mS.") }
    count = @diagnostics.size
    @clock.schedule(1000)
    assert_equal count, @diagnostics.size
    @clock.reset
    refute @clock.ready?
    @clock.set_anchor(clock_id: 42, timestamp: 1000, time_ns: @now + 20_000_000)
    sample(local_time: @now - 100_000_000, offset: 20_000_000)
    count = @diagnostics.count { |kind, detail| kind == :clock_diagnostic && detail.start_with?("Clock jitter:") }
    assert @clock.ready?
    assert_equal count, @diagnostics.count { |kind, detail| kind == :clock_diagnostic && detail.start_with?("Clock jitter:") }
  end

  def test_clock_unavailable_warnings_only_on_status_transition
    @clock.set_anchor(clock_id: 42, timestamp: 1000, time_ns: @now)
    @source.reading = Timing::ClockReading.new(:clock_service_unavailable, nil)
    2.times { refute @clock.ready? }
    assert_equal 1, @diagnostics.count { |entry| entry == [:warning, "Can't access the NQPTP clock. Is NQPTP running?"] }
    @source.reading = Timing::ClockReading.new(:clock_version_mismatch, nil)
    refute @clock.ready?
    assert_includes @diagnostics, [:warning, "This version of shairport-2 is not compatible with the installed version of NQPTP. Please update."]
  end

  private

  def sample(local_time:, offset:)
    @source.reading = Timing::ClockReading.new(:clock_ok, Timing::ClockSample.new(42, local_time, offset, 0))
  end
end
