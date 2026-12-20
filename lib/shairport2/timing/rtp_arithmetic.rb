module Shairport2
  module Timing
    module RtpArithmetic
      SEQUENCE_MASK = (1 << 16) - 1
      TIMESTAMP_MASK = (1 << 32) - 1
      TIME_MASK = (1 << 64) - 1
      TIME_SIGN_BIT = 1 << 63
      TIME_MINIMUM = -TIME_SIGN_BIT
      TIME_WRAP = 1 << 64

      def self.wrap_sequence(value) = value & SEQUENCE_MASK
      def self.wrap_timestamp(value) = value & TIMESTAMP_MASK
      def self.sequence_distance(left, right) = wrap_sequence(left - right)
      def self.sequence_difference(left, right) = signed_difference(left, right, SEQUENCE_MASK)
      def self.timestamp_difference(left, right) = signed_difference(left, right, TIMESTAMP_MASK)
      def self.time_difference(left, right)
        difference = left - right
        # Most local clock differences already fit in a signed 64-bit value.
        # Avoid allocating a wrapped unsigned integer in that common case.
        return difference if difference >= TIME_MINIMUM && difference < TIME_SIGN_BIT

        wrapped = difference & TIME_MASK
        wrapped < TIME_SIGN_BIT ? wrapped : wrapped - TIME_WRAP
      end

      def self.signed_difference(left, right, mask)
        value = (left - right) & mask
        value > mask / 2 ? value - mask - 1 : value
      end

      private_class_method :signed_difference
    end
  end
end
