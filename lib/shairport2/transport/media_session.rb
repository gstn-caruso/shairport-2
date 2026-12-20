require "socket"
require_relative "datagram_channel"
require_relative "resend_coordinator"
require_relative "control_packet"
require_relative "realtime_audio"
require_relative "buffered_tcp_transport"
require_relative "buffered_block_input"
require_relative "buffered_playback_policy"
require_relative "buffered_flush_policy"
require_relative "buffered_diagnostics"
require_relative "media_clock"
require_relative "../audio/playback_worker"
require_relative "../timing/shared_rtp_timing_settings"
require_relative "../monitoring/playback_statistics"
require_relative "../monitoring/statistics_formatter"
require_relative "realtime_scheduling"

module Shairport2
  module Transport
    # Owns the data and control paths of one negotiated AirPlay audio stream.
    # The RTSP session controls its lifetime and principal/output ownership.
    class MediaSession
      AUDIO_BUFFER_SIZE = 8 * 1024 * 1024
      REALTIME_SCHEDULING = RealtimeScheduling.new
      attr_reader :data_port, :control_port

      def initialize(settings:, output:, volume:, clock_source:, local_address:, stream_type:, key:,
                     sample_rate: nil, frames_per_packet: nil, shared_timing: nil, connection_id: 0, client_name: nil, diagnostic: nil,
                     realtime_scheduling: REALTIME_SCHEDULING)
        raise ArgumentError, "Unsupported stream type" unless [96, 103].include?(stream_type)

        @settings = settings
        @output = output
        @diagnostic = diagnostic
        @realtime_scheduling = realtime_scheduling
        @connection_id = connection_id
        @client_name = client_name
        @statistics = Monitoring::PlaybackStatistics.new
        @realtime = stream_type == 96
        @key = (key || "").b.freeze
        @shared_timing = shared_timing || Timing::SharedRtpTimingSettings.new(settings.output.buffers.latency_offset_seconds)
        @state = Mutex.new
        @changed = ConditionVariable.new
        @joining = Mutex.new
        @workers = []
        @playing = @realtime
        @stopping = @started = @closed = false
        @latency_frames = @latency_warning_issued = 0
        @buffer = Audio::AudioPacketBuffer.new
        @timing = Timing::PlaybackTiming.new
        @buffered_flush = BufferedFlushPolicy.new
        @remote_peer = RemoteControlPeer.new
        @resender = ResendCoordinator.new
        @pipeline = Audio::AudioPipeline.new(settings: settings, output: output, volume: volume,
          decode_error: ->(error, _length) { report(:decode_error, error) })
        @pipeline.input_audio.set_setup_sample_rate(sample_rate) if sample_rate
        @pipeline.input_audio.set_setup_packet_frames(frames_per_packet) if frames_per_packet
        @clock = MediaClock.new(source: clock_source, shared_timing: @shared_timing,
                                sample_rate: -> { @pipeline.input_audio.sample_rate }, connection_id: connection_id, diagnostic: diagnostic)
        begin
          control_socket = bind_socket(local_address, Socket::SOCK_DGRAM)
          @control_port = control_socket.local_address.ip_port
          @control = DatagramChannel.new(control_socket)
          data_socket = bind_socket(local_address, @realtime ? Socket::SOCK_DGRAM : Socket::SOCK_STREAM)
          @data_port = data_socket.local_address.ip_port
          if @realtime
            @realtime_channel = DatagramChannel.new(data_socket)
          else
            data_socket.listen(128)
            @listener = data_socket
            @tcp = BufferedTcpTransport.new(@listener, capacity: AUDIO_BUFFER_SIZE)
          end
        rescue Exception
          @control&.close
          @realtime_channel&.close
          control_socket&.close unless control_socket&.closed?
          data_socket&.close unless data_socket&.closed?
          @pipeline.close
          raise
        end
      end

      def audio_buffer_size
        AUDIO_BUFFER_SIZE
      end

      def start
        began = false
        @state.synchronize do
          raise TransportError.new(:already_started) if @started || @closed || @stopping

          began = @started = true
          @pipeline.reset_for_play
          @statistics.reset_for_play
          @tcp&.start
          @control.activate
          stream_type = @realtime ? :realtime : :buffered
          formatter = Monitoring::StatisticsFormatter.new(stream: stream_type, has_delay: true,
            has_backend_stats: false, debug_enabled: @settings.diagnostics.verbosity != 0)
          playback = Audio::PlaybackWorker.new(settings: @settings, buffer: @buffer, pipeline: @pipeline,
            output: @output, clock: @clock, timing: @timing, running: method(:running?),
            enabled: method(:playback_enabled?), diagnostic: @diagnostic, statistics: @statistics,
            formatter: formatter, connection_id: @connection_id, stream_type: stream_type, client_name: @client_name)
          launch("audio-control") { control_loop }
          if @realtime
            launch("ap2_ra_#{@connection_id}") { realtime_loop }
          else
            launch("ap2_ba_#{@connection_id}", priority: 2) { buffered_loop }
          end
          launch("player_#{@connection_id}", priority: 3) { playback.run }
        end
        self
      rescue Exception
        stop if began
        raise
      end

      def set_anchor(clock_id:, timestamp:, time_ns:)
        @clock.set_anchor(clock_id: clock_id, timestamp: timestamp, time_ns: time_ns)
        @state.synchronize { @changed.broadcast }
      end

      def playback_enabled=(enabled)
        @state.synchronize do
          @playing = !!enabled
          @changed.broadcast
        end
        unless enabled
          @clock.reset
          flush
        end
      end

      def input_sample_rate
        @pipeline.input_audio.sample_rate
      end

      def playing?
        @state.synchronize { @started && !@stopping && !@closed }
      end

      def playback_enabled?
        @state.synchronize { @playing && !@stopping }
      end

      def flush(timestamp: 0)
        id = @buffer.request_flush(Timing::RtpArithmetic.wrap_timestamp(timestamp))
        @statistics.reset_input_epoch
        id
      end

      def statistics_snapshot
        @statistics.snapshot
      end

      def flush_buffered(until_sequence:, until_timestamp:, from_sequence: nil, from_timestamp: nil)
        if from_sequence.nil?
          @buffered_flush.request_immediate(until_sequence: until_sequence, until_timestamp: until_timestamp)
          self.playback_enabled = false
          true
        else
          @buffered_flush.request_deferred(from_sequence: from_sequence, from_timestamp: from_timestamp || 0,
            until_sequence: until_sequence, until_timestamp: until_timestamp)
        end
      end

      def stop
        @joining.synchronize do
          return if @closed

          request_stop
          begin
            @workers.each(&:join)
            @tcp&.join
          ensure
            @control&.close
            @realtime_channel&.close
            @listener&.close unless @listener&.closed?
            @remote_peer.clear
            @pipeline.close
            @state.synchronize { @closed = true }
          end
        end
      end

      private

      def bind_socket(address, type)
        info = type == Socket::SOCK_DGRAM ? Addrinfo.udp(address, 0) : Addrinfo.tcp(address, 0)
        socket = Socket.new(info.afamily, type, 0)
        begin
          socket.bind(info)
          socket
        rescue Exception
          socket.close
          raise
        end
      end

      def running?
        @state.synchronize { !@stopping }
      end

      def request_stop
        @state.synchronize do
          @stopping = true
          @playing = false
          @changed.broadcast
        end
        @control&.request_stop
        @realtime_channel&.request_stop
        @tcp&.request_stop
        @buffer.reset
      end

      def launch(name, priority: nil)
        @workers << Thread.new do
          Thread.current.name = name
          begin
            @realtime_scheduling.enable(priority, name: name, diagnostic: @diagnostic) if priority
            yield
          rescue StandardError => error
            report(:worker_error, error) if running?
            request_stop
          end
        end
      end

      def wait(seconds)
        @state.synchronize { @changed.wait(@state, seconds) unless @stopping }
      end

      def report(kind, data)
        @diagnostic&.call(kind, data)
      end

      def realtime_loop
        ingress = RealUdpIngress.new(drop_fraction: @settings.diagnostics.drop_packet_fraction)
        loop do
          packet = @realtime_channel.receive
          break if packet.status == :stopped

          result = ingress.handle(packet.bytes, key: @key, error_code: packet.error_code)
          if result.audio
            submit_realtime(result.audio)
          else
            report(:realtime_receive, result)
          end
        end
      end

      def submit_realtime(audio)
        submit_packet(format: Audio::AudioFormat.from_ssrc(0x0000face), sequence: audio.sequence,
          timestamp: audio.timestamp, timestamp_gap: 0, bytes: audio.plaintext, muted: false)
      end

      def control_loop
        coordinator = ControlPacketCoordinator.new(start_ns: @clock.now)
        loop do
          packet = @control.receive(timeout: 7)
          break if packet.status == :stopped

          live = ControlLiveSettings.new(@realtime, @pipeline.input_audio.sample_rate,
            @settings.output.buffers.backend_buffer_seconds, @shared_timing.offset_seconds,
            @state.synchronize { @latency_warning_issued != 0 }, @settings.diagnostics.drop_packet_fraction)
          effects = coordinator.handle(packet.bytes, settings: live, now_ns: @clock.now,
                                       error_code: packet.error_code)
          effects.each { |effect| apply_control_effect(effect, packet.peer) }
        end
      end

      def apply_control_effect(effect, peer)
        values = effect.details
        case effect.kind
        when :capture_peer_if_absent
          @remote_peer.capture_if_absent(peer)
        when :warn_and_zero_shared_offset
          @shared_timing.disable_for_insufficient_latency
          @state.synchronize { @latency_warning_issued = 1 }
        when :set_latency
          @state.synchronize { @latency_frames = Timing::RtpArithmetic.wrap_timestamp(values.fetch(:latency)) }
        when :set_anchor
          set_anchor(clock_id: values.fetch(:clock_id), timestamp: values.fetch(:anchor_frame), time_ns: values.fetch(:time_ns))
        when :reset_anchor
          @clock.reset
        when :retransmit
          begin
            submit_realtime(RealtimeEncryptedAudio.decode(values.fetch(:bytes), @key))
          rescue TransportError => error
            report(:realtime_rejected, error)
          end
        end
        report(:control_effect, effect)
      end

      def buffered_loop
        wait(0.001) while running? && !@clock.ready?
        desired = @settings.output.buffers.decoded_buffer_seconds
        policy = BufferedPlaybackPolicy.new(desired)
        diagnostics = BufferedDiagnostics.new(connection_id: @connection_id, desired_buffer_seconds: desired, diagnostic: @diagnostic)
        @buffer.reset
        block = nil
        needs_read = false
        while running?
          transition = policy.on_play_state(playback_enabled?)
          diagnostics.play(transition)
          if transition.reset_player
            @buffer.request_flush(0)
          end
          needs_read = true if transition.need_fresh_block
          if needs_read
            read = BufferedBlockInput.read(@tcp)
            @statistics.observe_buffered_bytes(read.prefix_remaining)
            @statistics.observe_buffered_bytes(read.body_remaining) if read.body_remaining
            diagnostics.read_result(read)
            break unless read.status == :complete

            block = BufferedAudioBlock.parse(read.bytes)
            format = Audio::AudioFormat.from_ssrc(block.ssrc)
            initial = @pipeline.input_audio.sample_rate.zero?
            diagnostics.packet(block, format, initial: initial, length: read.count)
            if format && initial
              @pipeline.prepare_decoder(format)
              policy.seed_player_sequence(block.sequence)
            end
            needs_read = false
          end
          unless block
            wait(0.01)
            next
          end
          flush_decision = @buffered_flush.evaluate(true, block.sequence, block.timestamp)
          flush_decision.events.each { |event| report(:buffered_flush, event) }
          if flush_decision.discard_current
            needs_read = true
            next
          end
          format = Audio::AudioFormat.from_ssrc(block.ssrc)
          unless format
            needs_read = true
            next
          end
          scheduled = @clock.schedule(block.timestamp)
          rate = @pipeline.input_audio.sample_rate
          frames = @pipeline.input_audio.frames_per_packet
          admission = policy.admit(scheduled, @clock.now, frames, rate)
          diagnostics.admission(block, admission)
          if [:wait_clock, :wait_packet].include?(admission.kind)
            wait(admission.wait_us.fdiv(1_000_000))
          else
            prepare_buffered(block, format, policy, rate, diagnostics) if admission.kind == :prepare
            needs_read = true
          end
        end
      end

      def prepare_buffered(block, format, policy, rate, diagnostics)
        bytes = block.prepare(codec: format.codec, key: @key, input_rate: rate,
                              aac_channel_configuration: format.aac_channel_configuration)
        diagnostics.unsupported_rate(rate) if format.aac? && ![44100, 48000].include?(rate)
        submission = policy.plan_authenticated(block.timestamp, format.aac?, format.frames_per_packet)
        diagnostics.submission(block, format, submission, rate)
        return if submission.skip_too_old

        samples = submit_packet(format: format, sequence: submission.sequence, timestamp: block.timestamp,
          timestamp_gap: submission.gap, bytes: bytes, muted: submission.mute)
        policy.did_submit(block.timestamp, samples)
      rescue TransportError => error
        diagnostics.preparation_error(block, error)
      end

      def submit_packet(format:, sequence:, timestamp:, timestamp_gap:, bytes:, muted:)
        rate = @pipeline.input_audio.sample_rate
        latency_frames = @state.synchronize { @latency_frames }
        resend = @settings.session.resend
        policy = Audio::RetryPolicy.new(first_check_after: (resend.first_check_seconds * 1_000_000_000).to_i,
          repeat_after: (resend.check_interval_seconds * 1_000_000_000).to_i,
          minimum_remaining: ((resend.last_check_seconds + @settings.output.buffers.backend_buffer_seconds) * 1_000_000_000).to_i,
          playback_latency: rate.positive? ? latency_frames * 1_000_000_000 / rate : 0)
        now = @clock.now
        observe = lambda do |kind|
          @timing.on_arrival(kind)
          @statistics.record_arrival(now, timestamp, kind)
        end
        admission = @buffer.accept(sequence, now: now, policy: policy, observe: observe) do
          @pipeline.decode_packet(format: format, sequence: sequence, timestamp: timestamp,
                                  timestamp_gap: timestamp_gap, bytes: bytes, muted: muted)
        end
        unless @settings.diagnostics.disable_resend_requests
          admission.resend_ranges.each do |range|
            outcome = @resender.request(active: @control.active?, peer: @remote_peer.snapshot, channel: @control,
              first: range.first, count: range.count, now_ns: @clock.now,
              drop_fraction: @settings.diagnostics.drop_packet_fraction)
            @statistics.record_resend_requested
            report(:resend, outcome)
          end
        end
        admission.samples
      end
    end
  end
end
