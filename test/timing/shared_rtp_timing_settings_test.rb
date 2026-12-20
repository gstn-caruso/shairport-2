require "minitest/autorun"
require "shairport2/timing/shared_rtp_timing_settings"

class SharedRtpTimingSettingsTest < Minitest::Test
  Settings = Shairport2::Timing::SharedRtpTimingSettings

  def test_retains_initial_offset_until_permanently_disabled
    settings = Settings.new(-0.125)
    assert_equal(-0.125, settings.offset_seconds)
    settings.disable_for_insufficient_latency
    assert_equal 0.0, settings.offset_seconds
    settings.disable_for_insufficient_latency
    assert_equal 0.0, settings.offset_seconds
    assert_equal 0.25, Settings.new(0.25).offset_seconds
  end

  def test_concurrent_readers_observe_only_initial_or_disabled_offset
    settings = Settings.new(-0.125)
    ready = Queue.new
    reader = Thread.new do
      ready.push(true)
      100_000.times.all? { [-0.125, 0.0].include?(settings.offset_seconds) }
    end
    ready.pop
    settings.disable_for_insufficient_latency
    assert reader.value
    assert_equal 0.0, settings.offset_seconds
  end
end
