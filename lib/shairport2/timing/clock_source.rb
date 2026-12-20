# SPDX-License-Identifier: GPL-2.0-only
# Clock smoothing and wake-up rules adapted from NQPTP.
# Copyright (c) 2021-2022 Mike Brady.

require_relative "clock_sample"
require_relative "ptp_packet"
require_relative "rtp_arithmetic"

module Shairport2
  module Timing
    class ClockSource
      UINT64_MASK = PtpPacket::UINT64_MASK
      WARMUP = 1_000_000_000
      NEGATIVE_JITTER_LIMIT = -2_500_000

      attr_reader :peer

      def initialize(peer, awaken:)
        @peer = peer
        @family = ControlMessage.family(peer)
        @awaken = awaken
        @clock_id = @grandmaster_id = @priority1 = @priority2 = 0
        @announcements = @follow_ups = 0
        @wakeup_sent = false
        @previous_precise_origin = @identical_origins = 0
        @previous_grandmaster = @previous_offset = @previous_time = @mastership_start = 0
      end

      def matches?(address)
        peer.casecmp?(address)
      end

      def announce(packet)
        @clock_id = packet.clock_id
        @grandmaster_id = packet.grandmaster_id
        @priority1 = packet.priority1
        @priority2 = packet.priority2
        @announcements += 1 if @announcements < 5
        unless @wakeup_sent
          awaken
          @wakeup_sent = true
        end
      end

      def broadcast
        if @announcements == 3 && @follow_ups.zero?
          @announcements += 1
          awaken
        end
      end

      def announced?
        !@clock_id.zero?
      end

      def follow(packet, reception_time, reset:)
        return unless announced?

        @announcements = 0
        origin = packet.precise_origin
        observe_clock_progress(origin, reception_time)
        @follow_ups += 1 if @follow_ups < 100
        @previous_time = 0 if @previous_grandmaster != @grandmaster_id
        @previous_grandmaster = @grandmaster_id

        if reset
          @previous_offset = @previous_time = @mastership_start = 0
          return
        end

        offset = (origin + packet.correction - reception_time) & UINT64_MASK
        smoothed_offset = if @previous_time.zero?
                            @mastership_start = reception_time
                            offset
                          else
                            smooth(offset, reception_time)
                          end
        @previous_offset = smoothed_offset
        @previous_time = reception_time
        ClockSample.new(@grandmaster_id, reception_time, smoothed_offset, @mastership_start)
      end

      private

      def awaken
        @awaken.call(peer, @family, @priority1, @priority2)
      end

      def observe_clock_progress(origin, reception_time)
        if origin == @previous_precise_origin && @clock_id == @grandmaster_id
          @identical_origins += 1
          if @identical_origins == 8 * 60
            duration = @mastership_start.zero? ? 0 : reception_time - @mastership_start
            awaken if duration <= 62_000_000_000
          end
        else
          @identical_origins = 0
        end
        @previous_precise_origin = origin
      end

      def smooth(offset, reception_time)
        jitter = RtpArithmetic.time_difference(offset, @previous_offset)
        duration = @mastership_start.zero? ? 0 : reception_time - @mastership_start
        adjustment = if jitter.negative?
                       # C integer division truncates toward zero, including negative jitter.
                       limited = jitter < NEGATIVE_JITTER_LIMIT ? NEGATIVE_JITTER_LIMIT : jitter
                       duration > WARMUP ? -(limited.abs / 256) : 0
                     elsif duration < WARMUP
                       jitter
                     else
                       jitter / 16
                     end
        (@previous_offset + adjustment) & UINT64_MASK
      end
    end
  end
end
