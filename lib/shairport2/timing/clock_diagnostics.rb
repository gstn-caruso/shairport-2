require_relative "clock_sample"
require_relative "rtp_arithmetic"
require_relative "rtp_clock"

module Shairport2
  module Timing
    class ClockDiagnostics
      def initialize(&report)
        @report = report
        reset
      end

      def reset
        @old_sample = false
        @previous_offset = 0
        @previous_clock = 0
      end

      def observe(reading, now)
        return unless reading.status == :clock_ok

        sample = reading.sample
        mastership_age = RtpArithmetic.time_difference(now, sample.master_clock_start_time)
        return if mastership_age < RtpClock::MASTER_MINIMUM_AGE

        sample_age = RtpArithmetic.time_difference(now, sample.local_time)
        if sample_age > 300_000_000_000 && !@old_sample
          @report.call(format("The last PTP timing sample is pretty old: %f seconds.", sample_age * 1e-9))
          @old_sample = true
        elsif sample_age < 2_000_000_000 && @old_sample
          @report.call(format("The last PTP timing sample is no longer too old: %f seconds.", sample_age * 1e-9))
          @old_sample = false
        end

        jitter = RtpArithmetic.time_difference(sample.local_to_master_time_offset, @previous_offset)
        if @previous_offset.nonzero? && @previous_clock == sample.master_clock_id && jitter.abs > 3_000_000
          @report.call(format("Clock jitter: %.3f mS. Time since sample: %.3f mS. Time since start of mastership: %.3f seconds.",
                              jitter * 1e-6, sample_age * 1e-6, mastership_age * 1e-9))
        end
        @previous_offset = sample.local_to_master_time_offset
        @previous_clock = sample.master_clock_id
      end
    end
  end
end
