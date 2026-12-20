require_relative "../timing/rtp_clock"
require_relative "../timing/clock_diagnostics"
require_relative "../timing/rtp_arithmetic"

module Shairport2
  module Transport
    class MediaClock
      def initialize(source:, shared_timing:, sample_rate:, now: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond) },
                     connection_id: 0, diagnostic: nil)
        @source = source
        @shared_timing = shared_timing
        @sample_rate = sample_rate
        @now = now
        @clock = Timing::RtpClock.new
        @connection_id = connection_id
        @diagnostic = diagnostic
        @clock_diagnostics = Timing::ClockDiagnostics.new { |message| @diagnostic&.call(:clock_diagnostic, message) }
        @mutex = Mutex.new
      end

      def now
        @now.call
      end

      def set_anchor(clock_id:, timestamp:, time_ns:)
        @mutex.synchronize do
          @clock.set_anchor(clock_id, Timing::RtpArithmetic.wrap_timestamp(timestamp), time_ns, now)
          @diagnostic&.call(:clock_status, format("Connection %d: Set Anchor Clock: %x, rtptime: %u, networktime: %u.",
                                                 @connection_id, clock_id, timestamp, time_ns))
        end
      end

      def reset
        @mutex.synchronize do
          @clock.reset
          @clock_diagnostics.reset
          @diagnostic&.call(:clock_status, "Connection #{@connection_id}: Clear anchor information.")
        end
      end

      def ready?
        @mutex.synchronize { observe == :clock_ok }
      end

      def schedule(timestamp)
        @mutex.synchronize do
          observe
          @clock.local_time_for_frame(timestamp, @sample_rate.call, @shared_timing.offset_seconds)
        end
      end

      def frame_at(time)
        @mutex.synchronize do
          observe
          @clock.frame_for_local_time(time, @sample_rate.call, @shared_timing.offset_seconds)
        end
      end

      private

      def observe
        return :clock_no_anchor_info unless @clock.has_anchor?

        previous_status = @clock.status
        reading = @source.read
        time = now
        status = @clock.observe(reading, time)
        @clock_diagnostics.observe(reading, time)
        report_status(status, reading.sample&.master_clock_id || 0) if previous_status != status
        status
      end

      def report_status(status, clock_id)
        return unless @diagnostic

        kind, message = case status
                        when :clock_ok then [:clock_status, format("NQPTP master clock %x.", clock_id)]
                        when :clock_not_ready then [:clock_status, format("NQPTP master clock %x is available but not ready.", clock_id)]
                        when :clock_service_unavailable then [:clock_diagnostic, "NQPTP clock is not available."]
                        when :clock_access_error then [:clock_status, "Error accessing the NQPTP clock interface."]
                        when :clock_data_unavailable then [:clock_diagnostic, "Can not access NQPTP clock information."]
                        when :clock_no_master then [:clock_status, "No NQPTP master clock."]
                        when :clock_no_anchor_info then [:clock_status, "Awaiting clock anchor information."]
                        when :clock_version_mismatch then [:clock_status, "NQPTP clock interface mismatch."]
                        when :clock_not_synchronised then [:clock_diagnostic, "NQPTP clock is not synchronised."]
                        when :clock_not_valid then [:clock_status, "NQPTP clock information is not valid."]
                        else [:clock_diagnostic, "NQPTP clock reports an unrecognised status: #{status}."]
                        end
        @diagnostic.call(kind, "Connection #{@connection_id}: #{message}")
        if status == :clock_service_unavailable
          @diagnostic.call(:warning, "Can't access the NQPTP clock. Is NQPTP running?")
        elsif status == :clock_version_mismatch
          @diagnostic.call(:warning, "This version of shairport-2 is not compatible with the installed version of NQPTP. Please update.")
        end
      end
    end
  end
end
