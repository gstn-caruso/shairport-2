require "minitest/autorun"
require "timeout"
require "shairport2/session/principal_session"

class PrincipalSessionTest < Minitest::Test
  Session = Struct.new(:group_id, :group_contains_leader, :events, :feedback) do
    def stopped? = false
    def request_retirement; end
    def retire = events << :retired
    def stop_media = events << :stopped
  end

  def setup
    @publications = []
    @state = Shairport2::Session::PrincipalSession.new(status_flags: 4, publish: ->(snapshot) { @publications << snapshot })
    @first = Session.new("group", true, [], {"streams" => [{"type" => 96, "sr" => 44100.0}]})
    @second = Session.new(nil, false, [], nil)
  end

  def test_selection_serializes_interruption_and_stale_release
    assert_equal 4, @state.status_flags
    @state.select(@first)
    assert @state.current?(@first)
    assert_equal 2052, @state.status_flags
    assert_equal "group", @publications.last.group_id
    assert @publications.last.group_contains_leader
    assert_equal @first.feedback, @state.feedback
    @state.select(@first)
    assert_empty @first.events
    @state.select(@second)
    assert_equal [:retired], @first.events
    assert @state.current?(@second)
    refute @state.current?(@first)
    refute @state.release(@first)
    assert_empty @second.events
    refute @state.with_current(@first) { flunk }
    assert_equal :yes, @state.with_current(@second) { :yes }
    assert @state.release(@second)
    assert_equal [:stopped], @second.events
    assert_equal 4, @state.status_flags
    assert_nil @state.feedback
  end

  def test_retirement_failure_releases_principal_and_allows_retry
    @state.select(@first)
    @first.define_singleton_method(:retire) { raise IOError, "stop failed" }
    assert_raises(IOError) { @state.select(@second) }
    refute @state.current?(@first)
    refute @state.current?(@second)
    assert_equal 4, @state.status_flags
    assert_equal 4, @publications.last.status_flags
    @state.select(@second)
    assert @state.current?(@second)
  end

  def test_status_queries_and_home_access_remain_available_during_blocking_session_effect
    @state.select(@first)
    entered = Queue.new
    resume = Queue.new
    worker = Thread.new do
      @state.with_current(@first) do
        entered << true
        resume.pop
      end
    end
    entered.pop
    Timeout.timeout(1) do
      assert_equal 2052, @state.status_flags
      assert_equal "group", @state.advertisement.group_id
      assert_equal @first.feedback, @state.feedback
      @state.home_access = true
      assert_equal 3076, @state.status_flags
    end
  ensure
    resume << true
    worker&.join
  end

  def test_home_access_and_group_changes_publish_snapshot
    @state.select(@first)
    @state.home_access = true
    assert_equal 3076, @publications.last.status_flags
    @first.group_id = "new-group"
    @state.select(@first)
    assert_equal "new-group", @publications.last.group_id
    @state.release(@first)
    assert_equal 1028, @state.status_flags
    @state.home_access = false
    assert_equal 4, @publications.last.status_flags
  end
end
