require_relative "../timing/rtp_arithmetic"

module Shairport2
  module Audio
    RetryPolicy = Data.define(:first_check_after, :repeat_after, :minimum_remaining, :playback_latency) do
      def initialize(first_check_after: (1 << 64) - 1, repeat_after: 0, minimum_remaining: 0, playback_latency: 0)
        super
      end
    end
    ResendRange = Data.define(:first, :count)

    class RetransmissionPlanner
      CAPACITY = 1024
      Missing = Struct.new(:sequence, :noticed, :last_request)

      def initialize
        reset
      end

      def note_missing(sequence, now)
        @missing[sequence % CAPACITY] = Missing.new(sequence, now)
      end

      def resolve(sequence)
        @missing[sequence % CAPACITY] = nil if @missing[sequence % CAPACITY]&.sequence == sequence
      end

      def reset
        @missing = Array.new(CAPACITY)
      end

      def due(now, policy, first:, end_sequence:)
        count = Timing::RtpArithmetic.sequence_distance(end_sequence, first)
        return [] if count > CAPACITY

        ranges = []
        count.times do |offset|
          sequence = Timing::RtpArithmetic.wrap_sequence(first + offset)
          missing = @missing[sequence % CAPACITY]
          next unless missing && missing.sequence == sequence && request_due?(missing, now, policy)

          missing.last_request = now
          previous = ranges.last
          if previous && Timing::RtpArithmetic.wrap_sequence(previous.first + previous.count) == sequence
            ranges[-1] = previous.with(count: previous.count + 1)
          else
            ranges << ResendRange.new(sequence, 1)
          end
        end
        ranges.freeze
      end

      private

      def request_due?(missing, now, policy)
        return false if now < missing.noticed

        age = now - missing.noticed
        return false if age < policy.first_check_after || age > policy.playback_latency ||
                        policy.playback_latency - age < policy.minimum_remaining

        !missing.last_request || (now >= missing.last_request && now - missing.last_request >= policy.repeat_after)
      end
    end
  end
end
