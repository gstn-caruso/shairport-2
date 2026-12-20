require "minitest/autorun"
require "shairport2/monitoring/statistics_formatter"

class StatisticsFormatterTest < Minitest::Test
  Monitoring = Shairport2::Monitoring

  def test_reference_header_profiles
    headers = {
      [:buffered, false, false] => "", [:buffered, false, true] => "Min Buffer Size",
      [:buffered, true, false] => "Av Sync Error (ms) | Net Sync PPM | All Sync PPM",
      [:buffered, true, true] => "Av Sync Error (ms) | Net Sync PPM | All Sync PPM | Av Sync Window (ms) | Min DAC Queue | Min Buffers | Min Buffer Size",
      [:realtime, false, false] => "Missing | Resend Reqs",
      [:realtime, false, true] => "Missing |   Late | Too Late | Resend Reqs | Min Buffers | Max Buffers | Received FPS",
      [:realtime, true, false] => "Av Sync Error (ms) | All Sync PPM | Av Sync Window (ms) | Missing | Resend Reqs",
      [:realtime, true, true] => "Av Sync Error (ms) | Net Sync PPM | All Sync PPM | Av Sync Window (ms) | Missing |   Late | Too Late | Resend Reqs | Min DAC Queue | Min Buffers | Max Buffers | Received FPS"
    }
    headers.each do |(stream, delay, debug), expected|
      [false, true].each do |backend|
        suffix = delay && backend ? " | Output FPS (r) | Output FPS (c)" : ""
        assert_equal expected + suffix, formatter(stream, delay, backend, debug).header
      end
    end
  end

  def test_reference_rows_and_session_summary
    snapshot = Monitoring::PlaybackStatisticsSnapshot.new
    assert_equal "     4294967295", formatter(:buffered, false, false, true).row(snapshot)
    snapshot = snapshot.with(minimum_buffered_bytes: 12_000, missing: 42, resends: 3)
    assert_equal "            11k", formatter(:buffered, false, false, true).row(snapshot)
    assert_equal "     42             3", formatter(:realtime, false, false, false).row(snapshot)
    synced = formatter(:buffered, true, true, false)
    assert_equal "              0.00            0.0            0.0              N/A              N/A", synced.row(snapshot)
    summary = Monitoring::PlaybackSessionSummary.new
    assert_equal "Connection 7: Playback stopped. Total playing time 00:00:00.", synced.session(7, summary)
    summary = summary.with(elapsed_seconds: 3661, output_rate_available: true, raw_output_frames_per_second: 44099.25, corrected_output_frames_per_second: 44100.5)
    assert_equal "Connection 7: Playback stopped. Total playing time 01:01:01. Output: 44099.25 (raw), 44100.50 (corrected) frames per second.", synced.session(7, summary)
  end

  private

  def formatter(stream, delay, backend, debug)
    Monitoring::StatisticsFormatter.new(stream: stream, has_delay: delay, has_backend_stats: backend, debug_enabled: debug)
  end
end
