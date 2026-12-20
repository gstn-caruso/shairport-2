require "minitest/autorun"
require "shairport2/transport/realtime_scheduling"

class RealtimeSchedulingTest < Minitest::Test
  def test_workers_request_their_own_native_priority_and_report_one_fallback
    calls = Queue.new
    messages = Queue.new
    scheduler = ->(priority) do
      calls << [priority, Thread.current.native_thread_id]
      raise Errno::EPERM
    end
    scheduling = Shairport2::Transport::RealtimeScheduling.new(scheduler: scheduler)
    diagnostic = ->(*entry) { messages << entry }
    workers = [Thread.new { scheduling.enable(2, name: "ap2_ba_1", diagnostic: diagnostic) },
               Thread.new { scheduling.enable(3, name: "player_1", diagnostic: diagnostic) }]
    workers.each(&:join)
    requested = 2.times.map { calls.pop(true) }
    assert_equal [2, 3], requested.map(&:first).sort
    assert requested.none? { |_, native_id| native_id == Thread.current.native_thread_id }
    kind, message = messages.pop(true)
    assert_equal :notice, kind
    assert_match(/Can not set realtime properties of thread "(?:ap2_ba_1|player_1)"\./, message)
    assert messages.empty?
  end

  def test_invalid_native_priority_fails_on_worker_without_changing_the_main_thread
    scheduler = Shairport2::Native::RealtimeScheduler
    thread = Thread.new do
      assert_raises(Errno::EINVAL) { scheduler.enable(0) }
      before = Thread.current.native_thread_id
      Thread.pass
      assert_equal before, Thread.current.native_thread_id
    end
    thread.value
  end
end
