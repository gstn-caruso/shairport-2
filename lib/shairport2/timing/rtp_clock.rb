require_relative "clock_sample"
require_relative "rtp_arithmetic"

module Shairport2
  module Timing
    class RtpClock
      MASTER_MINIMUM_AGE = 400_000_000
      FALLBACK_WINDOW = 5_000_000_000
      NANOSECONDS_PER_SECOND = 1_000_000_000

      RemoteAnchor = Data.define(:clock_id, :frame, :time)
      LocalAnchor = Data.define(:frame, :time, :updated_at, :valid_since)

      attr_reader :status

      def initialize
        reset
      end

      def reset
        @remote = @local = nil
        @status = :clock_no_anchor_info
      end

      def has_anchor? = !@remote.nil?
      def reference_frame = @remote&.frame || 0
      def local_anchor_time = @local&.time

      def set_anchor(id, frame, time, now)
        if @remote && @local && @remote.clock_id == id &&
           (@remote.frame != frame || @remote.time != time) &&
           RtpArithmetic.time_difference(now, @local.valid_since) < FALLBACK_WINDOW
          @local = nil
        end
        @remote = RemoteAnchor.new(id, frame, time)
      end

      def observe(reading, now)
        return @status = :clock_no_anchor_info unless @remote

        @status = reading.status
        return @status unless @status == :clock_ok

        sample = reading.sample
        if RtpArithmetic.time_difference(now, sample.master_clock_start_time) < MASTER_MINIMUM_AGE
          return @status = :clock_not_valid
        end

        if sample.master_clock_id != @remote.clock_id
          return @status = :clock_not_valid unless @local

          if RtpArithmetic.time_difference(now, @local.updated_at) > FALLBACK_WINDOW
            time = (@local.time + sample.local_to_master_time_offset) & RtpArithmetic::TIME_MASK
            @remote = RemoteAnchor.new(sample.master_clock_id, @remote.frame, time)
          end
        else
          valid_since = @local ? @local.valid_since : sample.master_clock_start_time
          local_time = (@remote.time - sample.local_to_master_time_offset) & RtpArithmetic::TIME_MASK
          @local = LocalAnchor.new(@remote.frame, local_time, now, valid_since)
        end
        @status
      end

      def anchor_frame(rate, latency)
        return unless @local

        RtpArithmetic.wrap_timestamp(@local.frame - (latency * rate).to_i)
      end

      def local_time_for_frame(frame, rate, latency)
        return unless @status == :clock_ok && @local && !rate.zero?

        difference = RtpArithmetic.timestamp_difference(frame, anchor_frame(rate, latency))
        elapsed = truncate_divide(difference * NANOSECONDS_PER_SECOND, rate)
        (@local.time + elapsed) & RtpArithmetic::TIME_MASK
      end

      def frame_for_local_time(time, rate, latency)
        return unless @status == :clock_ok && @local && !rate.zero?

        elapsed = RtpArithmetic.time_difference(time, @local.time)
        difference = truncate_divide(elapsed * rate, NANOSECONDS_PER_SECOND)
        RtpArithmetic.wrap_timestamp(anchor_frame(rate, latency) + difference)
      end

      private

      def truncate_divide(numerator, denominator)
        numerator.negative? ? -(numerator.abs / denominator) : numerator / denominator
      end
    end
  end
end
