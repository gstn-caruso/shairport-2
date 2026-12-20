require "minitest/autorun"
require "shairport2/monitoring/unfixable_error"

class UnfixableErrorTest < Minitest::Test
  def handler(configured)
    @calls = []
    hooks = Object.new
    calls = @calls
    hooks.define_singleton_method(:unfixable_error) { |reason| calls << [:hook, reason] }
    Shairport2::Monitoring::UnfixableError.new(configured: configured, hooks: hooks, diagnostic: ->(*entry) { calls << entry },
                                               stop: -> { calls << :stop })
  end

  def test_configured_hook_runs_once_for_concurrent_reports
    monitor = handler(true)
    threads = 4.times.map { Thread.new { monitor.report("output_device_stalled", phase: :preroll) } }
    threads.each(&:join)
    assert_equal [[:hook, "output_device_stalled"]], @calls
    refute monitor.failed?
  end

  def test_unconfigured_preroll_requests_failure_and_shutdown_once
    monitor = handler(false)
    2.times { monitor.report("output_device_stalled", phase: :preroll) }
    assert_equal [[:fatal, 'an unrecoverable error, "output_device_stalled", has been detected.'], :stop], @calls
    assert monitor.failed?
  end

  def test_playback_stall_without_hook_reports_warning_without_exit
    monitor = handler(false)
    monitor.report("output_device_stalled", phase: :playback)
    assert_equal :warning, @calls.first.first
    assert_equal 1, @calls.size
    refute monitor.failed?
  end
end
