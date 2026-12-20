require_relative "rtp_arithmetic"

module Shairport2
  module Timing
    class PrerollObservation < Data.define(:now, :first_frame_time, :has_delay, :delay_measured, :delay_status, :delay_frames)
      def initialize(now:, first_frame_time: nil, has_delay:, delay_measured: false, delay_status: 0, delay_frames: 0)
        super(now: now, first_frame_time: first_frame_time, has_delay: has_delay,
              delay_measured: delay_measured, delay_status: delay_status, delay_frames: delay_frames)
      end
    end
    PrerollPolicy = Data.define(:output_rate, :automatic_lead_in, :lead_in_ns)
    PrerollAction = Data.define(:revision, :silence_frames, :maximum_chunk_frames, :query_delay)

    class ReleaseObservation < Data.define(:now, :target_time, :delay_status, :delay_frames)
      def initialize(now:, target_time: nil, delay_status: -1, delay_frames: 0)
        super(now: now, target_time: target_time, delay_status: delay_status, delay_frames: delay_frames)
      end
    end

    class PlaybackTiming
      Start = Data.define(:timestamp, :revision, :configure_output)
      ReleaseTarget = Data.define(:timestamp, :frame, :desired_frames, :revision)

      def initialize
        @mutex = Mutex.new
        @revision = 0
        @buffering = true
        @primed = false
        @first_timestamp = @first_time = 0
      end

      def reset_for_play = @mutex.synchronize { restart(false) }
      def on_flush = @mutex.synchronize { restart(false) }
      def on_resync = @mutex.synchronize { restart(true) }

      def begin_packet_wait
        @mutex.synchronize do
          @primed = false
          @revision += 1
        end
      end

      def on_buffer_reset
        @mutex.synchronize do
          @buffering = true
          @revision += 1
        end
      end

      def on_arrival(kind)
        @mutex.synchronize do
          return unless %i[first overflow].include?(kind)

          @first_timestamp = 0
          @buffering = true if kind == :overflow
          @revision += 1
        end
      end

      def start_with_ready_packet(timestamp)
        @mutex.synchronize do
          return unless @buffering

          configure = @first_timestamp.zero?
          @first_timestamp = timestamp if configure
          Start.new(@first_timestamp, @revision, configure)
        end
      end

      def plan_preroll(start, observation, policy)
        @mutex.synchronize do
          action = PrerollAction.new(@revision, 0, 0, false)
          return action if start.revision != @revision || !@buffering || policy.output_rate.zero?

          if start.configure_output || observation.has_delay
            unless observation.first_frame_time
              @first_timestamp = @first_time = 0
              return action
            end
            @first_timestamp = start.timestamp if start.configure_output
            @first_time = observation.first_frame_time
          end
          return action if @first_time.zero?

          lead = RtpArithmetic.time_difference(@first_time, observation.now)
          maximum_chunk = policy.output_rate / 10
          action = action.with(maximum_chunk_frames: maximum_chunk)
          if !observation.has_delay
            @buffering = false
            return action.with(silence_frames: [frames_for(lead, policy.output_rate), 0].max)
          end
          if lead.negative?
            @buffering = false
            return action
          end
          return action if !policy.automatic_lead_in && lead > policy.lead_in_ns
          return action.with(query_delay: true) if @primed && !observation.delay_measured
          return action if @primed && observation.delay_status != 0

          gap = frames_for(lead, policy.output_rate) - (@primed ? observation.delay_frames : 0)
          @buffering = false if gap < maximum_chunk
          action.with(silence_frames: [[gap, 0].max, maximum_chunk].min)
        end
      end

      def may_apply?(action)
        @mutex.synchronize { action.revision == @revision }
      end

      def mark_silence_submitted(action)
        @mutex.synchronize { @primed = true if action.revision == @revision }
      end

      def release_target_frame(timestamp, desired_frames)
        @mutex.synchronize do
          ReleaseTarget.new(timestamp, RtpArithmetic.wrap_timestamp(timestamp - desired_frames), desired_frames, @revision)
        end
      end

      def should_release?(target, observation)
        @mutex.synchronize do
          return false if target.revision != @revision || @buffering
          return true if target.timestamp.zero?
          return false unless observation.target_time
          return true if (@first_timestamp == target.timestamp || observation.delay_status != 0) &&
                         observation.now >= observation.target_time
          return true if @first_timestamp != target.timestamp && observation.delay_status.zero? &&
                         [observation.delay_frames, 0].max < target.desired_frames

          RtpArithmetic.time_difference(observation.now, observation.target_time).abs > 10_000_000_000
        end
      end

      def first_frame?(timestamp)
        @mutex.synchronize { @first_timestamp == timestamp }
      end

      private

      def restart(primed)
        @buffering = true
        @first_timestamp = @first_time = 0
        @primed = primed
        @revision += 1
      end

      def frames_for(nanoseconds, rate)
        magnitude = nanoseconds.abs * rate / 1_000_000_000
        nanoseconds.negative? ? -magnitude : magnitude
      end
    end
  end
end
