require "minitest/autorun"
require "timeout"
require "shairport2/monitoring/activity_monitor"

class ActivityMonitorTest < Minitest::Test
  class Hooks
    attr_reader :events
    def initialize = @events = Queue.new
    def before_active = @events << :active
    def after_active(blocking: nil) = @events << [:inactive, blocking]
  end

  def setup
    @hooks = Hooks.new
  end

  def teardown
    @monitor&.close
  end

  def test_zero_timeout_deactivates_synchronously_and_ignores_repeated_signals
    @monitor = Shairport2::Monitoring::ActivityMonitor.new(timeout: 0, hooks: @hooks)
    @monitor.signify(false)
    assert @hooks.events.empty?
    @monitor.signify(true)
    @monitor.signify(true)
    assert_equal :active, @monitor.status
    assert_equal :active, @hooks.events.pop(true)
    @monitor.signify(false)
    assert_equal :inactive, @monitor.status
    assert_equal [:inactive, nil], @hooks.events.pop(true)
    @monitor.signify(false)
    assert @hooks.events.empty?
  end

  def test_timeout_reactivation_and_shutdown
    @monitor = Shairport2::Monitoring::ActivityMonitor.new(timeout: 0.1, hooks: @hooks)
    @monitor.signify(true)
    assert_equal :active, @hooks.events.pop(true)
    @monitor.signify(false)
    assert_equal :timing_out, @monitor.status
    @monitor.signify(true)
    assert_equal :active, @monitor.status
    @monitor.signify(false)
    assert_equal [:inactive, false], Timeout.timeout(2) { @hooks.events.pop }
    assert_equal :inactive, @monitor.status
    @monitor.signify(true)
    assert_equal :active, @hooks.events.pop(true)
    @monitor.close
    assert_equal [:inactive, nil], @hooks.events.pop(true)
    assert_equal :inactive, @monitor.status
    @monitor.close
    assert @hooks.events.empty?
  end

  def test_status_remains_accessible_during_a_blocking_activation_and_stop_closes_admission
    release = Queue.new
    @hooks.define_singleton_method(:before_active) do
      events << :active
      release.pop
    end
    @monitor = Shairport2::Monitoring::ActivityMonitor.new(timeout: 0, hooks: @hooks)
    activation = Thread.new { @monitor.signify(true) }
    begin
      assert_equal :active, Timeout.timeout(1) { @hooks.events.pop }
      status = Thread.new { @monitor.status }
      assert status.join(1), "Status blocked behind an external command"
      assert_equal :active, status.value
      stopping = Thread.new { @monitor.close }
      refute stopping.join(0.05), "Stop must serialize after the admitted activation"
      late = Thread.new { @monitor.signify(true) }
      release << true
      [activation, stopping, late].each { |worker| assert worker.join(1) }
      assert_equal [:inactive, nil], @hooks.events.pop(true)
      assert_equal :inactive, @monitor.status
      assert @hooks.events.empty?
    ensure
      release << true
      [activation, status, stopping, late].compact.each { |worker| worker.join(2) }
    end
  end
end
