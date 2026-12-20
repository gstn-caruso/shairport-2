require "minitest/autorun"
require "shairport2/timing/rtp_arithmetic"

class RtpArithmeticTest < Minitest::Test
  Arithmetic = Shairport2::Timing::RtpArithmetic

  def test_sequence_distance_retains_wire_width_and_signed_direction
    assert_equal 0, Arithmetic.wrap_sequence(65_536)
    assert_equal 65_535, Arithmetic.wrap_sequence(-1)
    assert_equal 1, Arithmetic.sequence_distance(0, 65_535)
    assert_equal 65_535, Arithmetic.sequence_distance(65_535, 0)
    assert_equal 1, Arithmetic.sequence_difference(0, 65_535)
    assert_equal(-1, Arithmetic.sequence_difference(65_535, 0))
    assert_equal(-32_768, Arithmetic.sequence_difference(32_768, 0))
  end

  def test_timestamp_and_time_differences_preserve_signed_wraparound
    assert_equal 0, Arithmetic.wrap_timestamp(1 << 32)
    assert_equal 0xffffffff, Arithmetic.wrap_timestamp(-1)
    assert_equal 20, Arithmetic.timestamp_difference(9, 0xffffffff - 10)
    assert_equal(-20, Arithmetic.timestamp_difference(0xffffffff - 10, 9))
    assert_equal(-0x80000000, Arithmetic.timestamp_difference(0x80000000, 0))
    assert_equal(-1, Arithmetic.time_difference((1 << 64) - 1, 0))
    assert_equal 1, Arithmetic.time_difference(0, (1 << 64) - 1)
  end

  def test_time_difference_handles_the_signed_boundary_and_multiple_wraps
    sign = 1 << 63
    wrap = 1 << 64
    assert_equal sign - 1, Arithmetic.time_difference(sign - 1, 0)
    assert_equal(-sign, Arithmetic.time_difference(sign, 0))
    assert_equal(-sign, Arithmetic.time_difference(0, sign))
    assert_equal sign - 1, Arithmetic.time_difference(0, sign + 1)
    assert_equal 7, Arithmetic.time_difference(3 * wrap + 7, 0)
    assert_equal(-7, Arithmetic.time_difference(0, 3 * wrap + 7))
  end
end
