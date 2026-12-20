# SPDX-License-Identifier: GPL-2.0-only
# Timing peer selection and control behavior adapted from NQPTP.
# Copyright (c) 2021-2022 Mike Brady.

require_relative "clock_source"

module Shairport2
  module Timing
    class CompanionClock
      CLEAR_SAMPLE = ClockSample.new(0, 0, 0, 0)
      STOP_VALIDITY = 2_250_000_000
      TIMING_VALIDITY = 5_000_000_000

      def initialize(name:, publish:, awaken:)
        @name = name
        @publish = publish
        @awaken = awaken
        @source = nil
        @active = @reset_smoothing = false
        @expiration = 0
      end

      def control(bytes, reception_time)
        message = ControlMessage.parse(bytes, name: @name)
        return unless message

        case message.command
        when "B"
          @reset_smoothing = true if !@active && (@expiration.zero? || @expiration < reception_time)
          @active = true
          @expiration = 0
        when "E"
          if @active
            @expiration = reception_time + STOP_VALIDITY
            @active = false
          end
        when "T"
          select_peer(message.peers.first, reception_time)
        end
      end

      def receive(bytes, peer, reception_time)
        return unless @source&.matches?(peer)

        packet = PtpPacket.parse(bytes)
        return unless packet

        case packet.type
        when 11
          @source.announce(packet)
        when 8
          return unless @source.announced?

          sample = @source.follow(packet, reception_time, reset: @reset_smoothing)
          @reset_smoothing = false
          @publish.call(@active ? sample : CLEAR_SAMPLE) if sample
        end
      end

      def broadcast(time)
        @source&.broadcast
        time + 50_000_000
      end

      private

      def select_peer(peer, time)
        unless peer
          @source = nil
          @active = false
          @publish.call(CLEAR_SAMPLE)
          return
        end

        # Repeated T messages while the clock is known to be awake keep smoothing.
        return if @source&.matches?(peer) && (@active || @expiration.nonzero? && time < @expiration)

        @source = ClockSource.new(peer, awaken: @awaken)
        @expiration = time + TIMING_VALIDITY
      end
    end
  end
end
