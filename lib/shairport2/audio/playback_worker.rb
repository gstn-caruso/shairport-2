require_relative "audio_pipeline"
require_relative "audio_packet_buffer"
require_relative "../timing/playback_timing"
require_relative "../timing/playback_sync"

module Shairport2
  module Audio
    # Owns playback-side timing, native conversion and PCM submission. The
    # receiver threads only decode and publish packets into the shared buffer.
    class PlaybackWorker
      def initialize(settings:, buffer:, pipeline:, output:, clock:, timing:, running:, enabled:,
                     statistics:, formatter:, connection_id:, stream_type:, client_name: nil, diagnostic: nil)
        @settings = settings
        @buffer = buffer
        @pipeline = pipeline
        @output = output
        @clock = clock
        @timing = timing
        @running = running
        @enabled = enabled
        @diagnostic = diagnostic
        @statistics = statistics
        @formatter = formatter
        @connection_id = connection_id
        @stream_type = stream_type
        @client_name = client_name
        @statistics_header_printed = false
        @unfixable_reported = false
        @resync_requested = false
        @sync = Timing::PlaybackSync.new
        @timing.reset_for_play
        @timing.begin_packet_wait
      end

      def run
        while @running.call
          revision = @buffer.revision
          progressed = step
          unless progressed
            @buffer.wait_for_change(revision,
              deadline_monotonic: Process.clock_gettime(Process::CLOCK_MONOTONIC) + wait_seconds)
          end
        end
      ensure
        begin
          @pipeline.flush
        rescue AudioError => error
          @diagnostic&.call(:output_error, error)
        end
        summary = @statistics.session_summary(@clock.now)
        if summary.has_observed_frame && @settings.diagnostics.statistics_requested
          @diagnostic&.call(:statistics, @formatter.session(@connection_id, summary))
        end
      end

      def step
        @output.poll if @pipeline.selected_output
        effect = @buffer.apply_flush
        @pipeline.flush if effect.flush_output
        if effect.reset_timing
          @timing.on_flush
          @sync.reset_for_play
        end
        return false unless @enabled.call && @pipeline.input_audio.decoded_format_valid? && @clock.ready?

        should_be = @clock.frame_at(@clock.now)
        @buffer.discard_packets_starting_before(should_be) if should_be
        front = @buffer.front
        return false unless front

        @timing.on_resync if @resync_requested
        preroll(front) if front.packet.ready
        desired = (@settings.output.buffers.backend_buffer_seconds * @pipeline.input_audio.sample_rate).to_i
        target = @timing.release_target_frame(front.packet.timestamp, desired)
        target_time = front.packet.ready ? @clock.schedule(target.frame) : nil
        status, delay = measure_delay
        observation = Timing::ReleaseObservation.new(now: @clock.now, target_time: target_time,
                                                      delay_status: status, delay_frames: delay)
        return false unless @timing.should_release?(target, observation)

        packet = @buffer.take_front_if(front.revision)
        return false unless packet

        @resync_requested = false
        if packet.is_a?(MissingAudioPacket)
          @statistics.record_missing_playback
          packet = missing_packet(packet)
        end
        play_packet(packet) if packet
        @timing.begin_packet_wait
        true
      rescue AudioError => error
        @diagnostic&.call(:audio_error, error)
        raise if [:backend_rejected, :unsupported_pcm, :pulse_connection_failed].include?(error.kind)

        @timing.on_resync
        false
      end

      private

      def preroll(front)
        start = @timing.start_with_ready_packet(front.packet.timestamp)
        return unless start

        if start.configure_output || !@pipeline.selected_output
          @pipeline.configure(AudioFormat.from_ssrc(front.packet.encoding), front.sample_format)
        end
        selected = @pipeline.selected_output
        return unless selected

        lead_in = @settings.output.buffers.silent_lead_in_seconds
        policy = Timing::PrerollPolicy.new(selected.sample_rate, lead_in.nil?, ((lead_in || 0) * 1_000_000_000).to_i)
        observation = Timing::PrerollObservation.new(now: @clock.now, first_frame_time: @clock.schedule(start.timestamp),
                                                     has_delay: true)
        action = @timing.plan_preroll(start, observation, policy)
        if action.query_delay
          status, delay = measure_delay(phase: :preroll)
          observation = observation.with(now: @clock.now, delay_measured: true, delay_status: status, delay_frames: delay)
          action = @timing.plan_preroll(start, observation, policy)
        end
        remaining = action.silence_frames
        while remaining.positive? && @timing.may_apply?(action) && @running.call && @enabled.call
          frames = [remaining, action.maximum_chunk_frames].min
          break if frames.zero?

          accepted = @pipeline.submit(@pipeline.silence(frames))
          break if accepted.zero?

          remaining -= accepted
          @timing.mark_silence_submitted(action)
        end
      end

      def missing_packet(packet)
        format = @pipeline.current_format
        return unless format

        missing = QueuedAudioPacket.new(format: format, sequence: packet.sequence, timestamp: 0,
                                        timestamp_gap: 0, frame: nil)
        missing.mute
        missing
      end

      def play_packet(packet)
        metadata = packet.metadata
        converted = @pipeline.convert_packet(packet)
        return if converted.bytes.empty?

        attempt = @statistics.record_playback_attempt(@clock.now)
        if metadata.timestamp.zero?
          silence = @pipeline.silence(@pipeline.input_audio.frames_per_packet)
          @pipeline.submit(silence)
          @statistics.record_submitted(silence.frames, 0, 0)
          return
        end

        selected = @pipeline.selected_output
        first_observed = @statistics.observe_frame(@buffer.occupancy)
        publish_interval(selected.sample_rate)
        publish_format(selected, packet.format) if first_observed

        measurement_start = @clock.now
        status, delay = measure_delay(phase: :playback)
        measured_at = @clock.now
        expected = @clock.schedule(metadata.timestamp)
        duration = Timing::RtpArithmetic.time_difference(@clock.now, measurement_start)
        @statistics.record_dac_queue([delay, 0].max) if status.zero?
        measured = status.zero? && !expected.nil?
        first = @timing.first_frame?(metadata.timestamp)
        sync_observation = Timing::SyncObservation.new(expected_frame_time: expected || 0,
          dac_measurement_time: measured_at, measurement_duration: duration, frames_in_dac: delay,
          retained_frames: converted.retained_frames, timestamp: metadata.timestamp,
          timestamp_gap: metadata.timestamp_gap, measured: measured,
          first_frame: first, input_rate: packet.format.sample_rate, output_rate: selected.sample_rate,
          block_frames: converted.frames, play_number: attempt.play_number)
        synchronization = @settings.synchronization
        decision = @sync.observe(sync_observation, Timing::SyncPolicy.new(true,
          (synchronization.drift_tolerance_seconds * 1_000_000_000).to_i, synchronization.resync_threshold_seconds))
        @statistics.record_sync(decision.window_spread_ns) if measured
        @diagnostic&.call(:sync_decision, decision) if @settings.diagnostics.verbosity > 2

        frames_played = 0
        if decision.silence_frames.positive?
          silence = @pipeline.silence(decision.silence_frames)
          @pipeline.submit(silence)
          frames_played += silence.frames
        end
        @resync_requested = decision.resync_next
        unless decision.drop_packet
          correction_style = synchronization.interpolation == :basic ? :basic : :vernier
          encoded = @pipeline.encode(converted, correction: Correction.new(correction_style, decision.correction_frames))
          discard = measured ? @sync.skip_from(encoded.frames) : Timing::PrefixDiscard.new(0, true)
          if discard.submit_block
            @pipeline.submit(encoded, skip_frames: discard.frames)
            frames_played += encoded.frames - discard.frames
          end
        end
        @statistics.record_submitted(frames_played, decision.error_frames, decision.correction_frames)
      end

      def publish_interval(output_rate)
        interval = @statistics.take_interval_if_due(output_rate)
        return unless interval && @settings.diagnostics.statistics_requested

        if interval.has_observed_frame
          unless @statistics_header_printed
            @diagnostic&.call(:statistics, @formatter.header)
            @statistics_header_printed = true
          end
          @diagnostic&.call(:statistics, @formatter.row(interval))
        else
          @diagnostic&.call(:statistics, "No frames received in the last sampling interval.")
        end
      end

      def publish_format(output, input)
        return unless @settings.diagnostics.statistics_requested

        stream = @stream_type == :realtime ? "Realtime" : "Buffered"
        source = @client_name ? "Source: \"#{@client_name}\". " : ""
        output_description = @stream_type == :realtime && !@client_name ? "" :
          "#{output.sample_rate}/#{output.sample_format.to_s.upcase}/#{output.channels}"
        @diagnostic&.call(:statistics, "Connection #{@connection_id}: AirPlay 2 #{stream} playback. " \
                                     "#{source}Input format: #{input.name}. Output format: #{output_description}.")
      end

      def measure_delay(phase: nil)
        return [-1, 0] unless @pipeline.selected_output

        [0, @output.latency_frames]
      rescue AudioError => error
        if phase && error.kind == :output_device_stalled && !@unfixable_reported
          @unfixable_reported = true
          @diagnostic&.call(:unfixable_error, [:output_device_stalled, phase].freeze)
        end
        [-1, 0]
      end

      def wait_seconds
        rate = @pipeline.input_audio.sample_rate
        rate.positive? ? [[4.0 * @pipeline.input_audio.frames_per_packet / rate, 0.002].max, 0.05].min : 0.01
      end
    end
  end
end
