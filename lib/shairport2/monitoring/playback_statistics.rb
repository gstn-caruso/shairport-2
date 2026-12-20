module Shairport2
  module Monitoring
    STATISTICS_DEFAULTS = {
      packets: 0, late: 0, too_late: 0, input_frames_per_second: 0.0, input_rate_available: false,
      play_number: 0, missing: 0, resends: 0, frames: 0, measurements: 0,
      sync_errors: 0, corrections: 0, absolute_corrections: 0, window_spread_ns: 0,
      minimum_dac_queue: (1 << 64) - 1, minimum_buffer_occupancy: (1 << 31) - 1,
      maximum_buffer_occupancy: -(1 << 31), minimum_buffered_bytes: -1, has_observed_frame: false,
      output_rate_available: false, raw_output_frames_per_second: 0.0, corrected_output_frames_per_second: 0.0,
      average_sync_error_ms: 0.0, average_window_ms: 0.0, corrections_ppm: 0.0, absolute_corrections_ppm: 0.0
    }.freeze

    PlaybackStatisticsSnapshot = Data.define(*STATISTICS_DEFAULTS.keys) do
      def initialize(**values)
        super(**STATISTICS_DEFAULTS.merge(values))
      end
    end
    PlaybackAttempt = Data.define(:play_number)
    OutputReading = Data.define(:status, :raw_time, :corrected_time, :queued_frames, :sent_frames)
    PlaybackSessionSummary = Data.define(:has_observed_frame, :output_rate_available, :elapsed_seconds,
                                         :raw_output_frames_per_second, :corrected_output_frames_per_second) do
      def initialize(has_observed_frame: false, output_rate_available: false, elapsed_seconds: 0,
                     raw_output_frames_per_second: 0.0, corrected_output_frames_per_second: 0.0)
        super
      end
    end

    # Counters are shared by the packet receiver and playback workers. Input
    # arrival and playback epochs reset on flush; the session totals survive.
    class PlaybackStatistics
      UINT64_MASK = (1 << 64) - 1
      UINT32_MASK = (1 << 32) - 1
      INTERVAL_FIELDS = %i[frames measurements sync_errors corrections absolute_corrections window_spread_ns
                           minimum_dac_queue minimum_buffer_occupancy maximum_buffer_occupancy minimum_buffered_bytes
                           has_observed_frame].freeze

      def initialize
        @mutex = Mutex.new
        reset_for_play
      end

      def reset_for_play
        @mutex.synchronize do
          @totals = STATISTICS_DEFAULTS.dup
          @arrivals_since_flush = @attempts_since_flush = @play_start = 0
          @input_start = @input_end = @output_start = nil
          @observed_frame = false
        end
      end

      def record_arrival(now, timestamp, kind)
        @mutex.synchronize do
          @totals[:packets] += 1
          @arrivals_since_flush += 1
          @totals[:late] += 1 if kind == :late
          @totals[:too_late] += 1 if kind == :too_late
          return unless kind == :first || kind == :in_order

          @input_end = [now, timestamp]
          if !@input_start && (500..510).cover?(@arrivals_since_flush)
            @input_start = @input_end
          end
        end
      end

      def has_arrivals?
        @mutex.synchronize { @totals[:packets].positive? }
      end

      def reset_input_epoch
        @mutex.synchronize do
          @arrivals_since_flush = @attempts_since_flush = 0
          @input_start = nil
        end
      end

      def snapshot
        @mutex.synchronize { snapshot_unlocked }
      end

      def record_output_reading(reading)
        @mutex.synchronize do
          if reading.status == 0 && @output_start
            raw_duration = signed_duration(reading.raw_time, @output_start.raw_time)
            corrected_duration = signed_duration(reading.corrected_time, @output_start.corrected_time)
            @totals[:output_rate_available] = raw_duration.positive? && corrected_duration.positive?
            if @totals[:output_rate_available]
              frames = (played(reading) - played(@output_start)) & UINT64_MASK
              @totals[:raw_output_frames_per_second] = 1e9 * frames / raw_duration
              @totals[:corrected_output_frames_per_second] = 1e9 * frames / corrected_duration
            end
          else
            @totals[:output_rate_available] = false if reading.status != 0
            @output_start = reading
          end
        end
      end

      def record_missing_playback
        @mutex.synchronize { @totals[:missing] += 1 }
      end

      def record_resend_requested
        @mutex.synchronize { @totals[:resends] += 1 }
      end

      def observe_buffered_bytes(bytes)
        @mutex.synchronize do
          current = @totals[:minimum_buffered_bytes]
          @totals[:minimum_buffered_bytes] = bytes if current.negative? || bytes < current
        end
      end

      def record_dac_queue(frames)
        @mutex.synchronize { @totals[:minimum_dac_queue] = [@totals[:minimum_dac_queue], frames].min }
      end

      def interval_due?(output_rate)
        @mutex.synchronize { interval_due_unlocked?(output_rate) }
      end

      def record_playback_attempt(now)
        @mutex.synchronize do
          @play_start = now if @totals[:play_number].zero?
          @attempts_since_flush += 1
          @totals[:play_number] += 1
          PlaybackAttempt.new(@totals[:play_number])
        end
      end

      def has_playback_since_flush?
        @mutex.synchronize { @attempts_since_flush.positive? }
      end

      def observe_frame(occupancy)
        @mutex.synchronize do
          first = !@observed_frame
          @observed_frame = @totals[:has_observed_frame] = true
          @totals[:minimum_buffer_occupancy] = [@totals[:minimum_buffer_occupancy], occupancy].min
          @totals[:maximum_buffer_occupancy] = [@totals[:maximum_buffer_occupancy], occupancy].max
          first
        end
      end

      def record_sync(window_spread_ns)
        @mutex.synchronize { @totals[:window_spread_ns] += window_spread_ns }
      end

      def record_submitted(frames, error, correction)
        @mutex.synchronize do
          @totals[:frames] += frames
          return if frames.zero?

          @totals[:measurements] += 1
          @totals[:sync_errors] += error
          @totals[:corrections] += correction
          @totals[:absolute_corrections] += correction.abs
        end
      end

      def take_interval_if_due(output_rate)
        @mutex.synchronize do
          return unless interval_due_unlocked?(output_rate)

          result = snapshot_unlocked
          if result.measurements.positive?
            result = result.with(average_sync_error_ms: 1000.0 * result.sync_errors / (result.measurements * output_rate),
                                 average_window_ms: 1e-6 * result.window_spread_ns / result.measurements,
                                 corrections_ppm: 1e6 * result.corrections / result.frames,
                                 absolute_corrections_ppm: 1e6 * result.absolute_corrections / result.frames)
          end
          INTERVAL_FIELDS.each { |field| @totals[field] = STATISTICS_DEFAULTS.fetch(field) }
          result
        end
      end

      def session_summary(now)
        @mutex.synchronize do
          elapsed = @totals[:play_number].zero? ? 0 : ((now - @play_start) & UINT64_MASK) / 1_000_000_000
          PlaybackSessionSummary.new(has_observed_frame: @observed_frame, elapsed_seconds: elapsed,
                                     output_rate_available: @totals[:output_rate_available],
                                     raw_output_frames_per_second: @totals[:raw_output_frames_per_second],
                                     corrected_output_frames_per_second: @totals[:corrected_output_frames_per_second])
        end
      end

      private

      def played(reading)
        reading.sent_frames - reading.queued_frames
      end

      def signed_duration(finish, start)
        ((finish - start + (1 << 63)) & UINT64_MASK) - (1 << 63)
      end

      def interval_due_unlocked?(output_rate)
        output_rate != 0 && @totals[:frames] > 8 * output_rate
      end

      def snapshot_unlocked
        if @input_start && (duration = (@input_end[0] - @input_start[0]) & UINT64_MASK).positive?
          frames = (@input_end[1] - @input_start[1]) & UINT32_MASK
          PlaybackStatisticsSnapshot.new(**@totals, input_rate_available: true, input_frames_per_second: 1e9 * frames / duration)
        else
          PlaybackStatisticsSnapshot.new(**@totals)
        end
      end
    end
  end
end
