require_relative "rtp_arithmetic"

module Shairport2
  module Timing
    class SyncObservation < Data.define(:expected_frame_time, :dac_measurement_time, :measurement_duration,
                                        :frames_in_dac, :retained_frames, :timestamp, :timestamp_gap, :measured,
                                        :first_frame, :input_rate, :output_rate, :block_frames, :play_number)
      DEFAULTS = {
        expected_frame_time: 0, dac_measurement_time: 0, measurement_duration: 0,
        frames_in_dac: 0, retained_frames: 0, timestamp: 0, timestamp_gap: 0,
        measured: false, first_frame: false, input_rate: 0, output_rate: 0,
        block_frames: 0, play_number: 0
      }.freeze

      def initialize(**values) = super(**DEFAULTS.merge(values))
    end

    SyncPolicy = Data.define(:enabled, :tolerance_ns, :resync_threshold_seconds)
    SyncDecision = Data.define(:error_ns, :error_frames, :window_spread_ns, :correction_frames,
                               :silence_frames, :drop_packet, :resync_next)
    PrefixDiscard = Data.define(:frames, :submit_block)

    class PlaybackSync
      SECOND = 1_000_000_000
      MAX_UNSIGNED = RtpArithmetic::TIME_MASK
      MAX_SIGNED = MAX_UNSIGNED / 2
      EMPTY_DECISION = SyncDecision.new(0, 0, 0, 0, 0, false, false)

      class Window
        SIZE = 40

        def initialize
          @values = []
          @next = 0
        end

        def add(error)
          @values[@next] = error
          @next = (@next + 1) % SIZE
          @highest = @lowest = @second_highest = @second_lowest = @values.first
          @values.each do |value|
            if value > @highest
              @second_highest = @highest
              @highest = value
            elsif value > @second_highest
              @second_highest = value
            elsif value < @lowest
              @second_lowest = @lowest
              @lowest = value
            elsif value < @second_lowest
              @second_lowest = value
            end
          end
        end

        def center
          sum = @second_highest + @second_lowest
          sum.negative? ? -(sum.abs / 2) : sum / 2
        end

        def spread = [@second_highest - @second_lowest, MAX_SIGNED].min
        def full? = @values.size == SIZE
        def crosses_zero? = @highest >= 0 && @lowest <= 0
      end
      private_constant :Window

      def initialize
        reset_for_play
      end

      def reset_for_play
        @window = Window.new
        @previous_retained = @pending_skip = 0
        @skipping_initial = false
      end

      def observe(observation, policy)
        return EMPTY_DECISION unless observation.measured && observation.input_rate.nonzero? && observation.output_rate.nonzero?
        return EMPTY_DECISION if observation.frames_in_dac > MAX_UNSIGNED - @previous_retained

        delay = frame_duration(observation.frames_in_dac + @previous_retained, observation.output_rate)
        @previous_retained = observation.retained_frames
        return EMPTY_DECISION unless delay && observation.measurement_duration.between?(0, 1_999_999)

        error_ns = RtpArithmetic.time_difference(observation.dac_measurement_time + delay, observation.expected_frame_time)
        error_frames = signed_frames_during(error_ns, observation.output_rate)
        return EMPTY_DECISION unless error_frames

        if @skipping_initial
          @pending_skip = [error_frames, 0].max
          @skipping_initial = false if @pending_skip.zero?
        end

        silence = 0
        if observation.first_frame || observation.timestamp_gap != 0
          gap = error_frames
          if observation.first_frame
            @skipping_initial = true
          elsif observation.timestamp_gap.negative?
            duration = frame_duration(-observation.timestamp_gap, observation.input_rate)
            gap = duration && frames_during(duration, observation.output_rate, rounded: true)
            return EMPTY_DECISION unless gap && gap <= MAX_SIGNED
          end
          if gap.positive?
            return EMPTY_DECISION if gap > MAX_UNSIGNED - @pending_skip

            @pending_skip += gap
            error_ns = 0
          elsif gap.negative?
            @pending_skip = 0
            @skipping_initial = false
            silence = -gap
            error_ns = error_frames = 0
          end
        end

        centered = spread = correction = 0
        if @pending_skip.zero?
          @window.add(error_ns)
          spread = @window.spread
          centered = @window.center
          correction = correction_for(observation, policy, centered)
        end
        seconds = centered * 1e-9
        drop = policy.enabled && observation.timestamp.nonzero? && policy.resync_threshold_seconds.positive? &&
          @window.full? && !@window.crosses_zero? && seconds.abs > policy.resync_threshold_seconds
        SyncDecision.new(error_ns, error_frames, spread, correction, silence, !!drop, !!drop && centered.negative?)
      end

      def skip_from(encoded_frames)
        return PrefixDiscard.new(0, true) if @pending_skip.zero?

        skipped = [@pending_skip, encoded_frames].min
        @pending_skip -= skipped
        @skipping_initial = false if @pending_skip.zero?
        PrefixDiscard.new(skipped, @pending_skip.zero?)
      end

      private

      def correction_for(observation, policy, centered)
        block = observation.block_frames
        return 0 unless policy.enabled && block.positive? && observation.play_number >= (10_240 + block - 1) / block

        correction = [1, block / 350].max
        return -correction if centered > policy.tolerance_ns
        return correction if centered < -policy.tolerance_ns

        0
      end

      def frame_duration(frames, rate)
        return if rate.zero?

        duration = frames * SECOND / rate
        duration if duration <= MAX_UNSIGNED
      end

      def frames_during(nanoseconds, rate, rounded: false)
        return if rate.zero?

        frames = (nanoseconds * rate + (rounded ? SECOND / 2 : 0)) / SECOND
        frames if frames <= MAX_UNSIGNED
      end

      def signed_frames_during(nanoseconds, rate)
        magnitude = frames_during(nanoseconds.abs, rate)
        return unless magnitude && magnitude <= MAX_SIGNED + (nanoseconds.negative? ? 1 : 0)

        nanoseconds.negative? ? -magnitude : magnitude
      end
    end
  end
end
