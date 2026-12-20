require "minitest/autorun"
require "shairport2/audio/retransmission_planner"

class RetransmissionPlannerTest < Minitest::Test
  Audio = Shairport2::Audio

  def setup
    @planner = Audio::RetransmissionPlanner.new
    @policy = Audio::RetryPolicy.new(first_check_after: 100, repeat_after: 50, minimum_remaining: 20, playback_latency: 1000)
    [65535, 0, 2].each { |sequence| @planner.note_missing(sequence, 1000) }
  end

  def due(now, start = 65535, finish = 3)
    @planner.due(now, @policy, first: start, end_sequence: finish).map { |range| [range.first, range.count] }
  end

  def test_wraparound_groups_initial_and_repeated_requests
    assert_empty due(999)
    assert_empty due(1099)
    assert_equal [[65535, 2], [2, 1]], due(1100)
    assert_empty due(1099)
    assert_empty due(1149)
    assert_equal [[65535, 2], [2, 1]], due(1150)
    @planner.resolve(0)
    assert_equal [[65535, 1], [2, 1]], due(1980)
    assert_empty due(1981)
    @planner.reset
    assert_empty due(2000)
  end

  def test_oversized_and_empty_windows_preserve_pending_requests
    assert_empty due(1100, 65535, 65535)
    assert_equal [[65535, 1]], due(1100, 65535, 0)
    @planner.reset
    1024.times { |offset| @planner.note_missing((65024 + offset) & 0xffff, 1000) }
    assert_empty due(1100, 65024, 513)
    assert_equal [[65024, 1024]], due(1100, 65024, 512)
  end
end
