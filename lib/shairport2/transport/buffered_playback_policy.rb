require_relative "../timing/rtp_arithmetic"

module Shairport2
  module Transport
    BufferedPlayAction = Data.define(:started, :stopped, :reset_player, :need_fresh_block)
    BufferedAdmission = Data.define(:kind, :warn_early, :wait_us, :lead_ns)
    BufferedSubmissionPlan = Data.define(:first, :mute, :skip_too_old, :sequence, :gap,
                                         :first_timestamp, :expected_timestamp)

    class BufferedPlaybackPolicy
      def initialize(desired_buffer_seconds)
        @desired_buffer_seconds = desired_buffer_seconds
        @playing = @early_warning = false
        @played_count = @player_sequence = @expected_timestamp = @first_timestamp = 0
      end

      def on_play_state(enabled)
        started = !@playing && enabled
        stopped = @playing && !enabled
        @played_count = 0 if stopped
        @playing = enabled
        BufferedPlayAction.new(started, stopped, stopped, started)
      end

      def admit(scheduled_ns, now_ns, frames, sample_rate)
        return BufferedAdmission.new(:wait_clock, false, 20_000, 0) unless scheduled_ns

        lead = Timing::RtpArithmetic.time_difference(scheduled_ns, now_ns)
        if @playing && lead * 1e-9 < @desired_buffer_seconds + 0.1
          @early_warning = false
          if !@played_count.zero? && Timing::RtpArithmetic.time_difference(scheduled_ns, 0) <= 0
            return BufferedAdmission.new(:drop_before_previous, false, 0, lead)
          end

          return BufferedAdmission.new(lead.negative? ? :consume_late : :prepare, false, 0, lead)
        end
        raise ArgumentError, "Buffered packet wait requires a positive sample rate" unless sample_rate.positive?

        warning = !@early_warning && lead * 1e-9 > @desired_buffer_seconds + 0.2
        @early_warning ||= warning
        BufferedAdmission.new(:wait_packet, warning, 2 * (1_000_000 * frames / sample_rate), lead)
      end

      def seed_player_sequence(sequence)
        @player_sequence = Timing::RtpArithmetic.wrap_sequence(sequence)
      end

      def plan_authenticated(timestamp, aac, frames)
        first = @played_count.zero?
        @first_timestamp = timestamp if first
        gap = first ? 0 : Timing::RtpArithmetic.timestamp_difference(timestamp, @expected_timestamp)
        BufferedSubmissionPlan.new(first, aac && (first || !gap.zero?), gap < -frames, @player_sequence,
                                   gap, @first_timestamp, @expected_timestamp)
      end

      def did_submit(timestamp, returned_frames)
        @player_sequence = Timing::RtpArithmetic.wrap_sequence(@player_sequence + 1)
        @expected_timestamp = Timing::RtpArithmetic.wrap_timestamp(timestamp + returned_frames)
        @played_count += 1
      end
    end
  end
end
