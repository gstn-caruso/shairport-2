require_relative "audio_error"
require_relative "pcm_output_queue"
require_relative "../native/pulse_audio"

module Shairport2
  module Audio
    SinkVolume = Data.define(:index, :values, :muted) do
      def unit_level
        [values.max, Native::PulseAudio::VOLUME_NORM].min.fdiv(Native::PulseAudio::VOLUME_NORM)
      end
    end

    # A Ruby thread services the native mainloop independently of packet
    # arrivals. Native callbacks execute under the same mutex as caller-driven
    # operations, without foreign native threads holding Ruby locks.
    class PulseOutput
      NATIVE = Native::PulseAudio
      UINT32_MAX = (1 << 32) - 1
      SIZE_MAX = (1 << (FFI.type_size(:size_t) * 8)) - 1
      SAMPLE_FORMATS = { s16_le: ["s16le", 16].freeze, s16_be: ["s16be", 16].freeze,
                         s32_le: ["s32le", 32].freeze, s32_be: ["s32be", 32].freeze }.freeze
      CHANNEL_NAMES = {
        "mono" => "FC", "front-left" => "FL", "front-right" => "FR",
        "front-center" => "FC", "rear-center" => "BC", "rear-left" => "BL",
        "rear-right" => "BR", "lfe" => "LFE", "front-left-of-center" => "FLC",
        "front-right-of-center" => "FRC", "side-left" => "SL", "side-right" => "SR",
        "top-center" => "TC", "top-front-left" => "TFL", "top-front-right" => "TFR",
        "top-front-center" => "TFC", "top-rear-left" => "TBL", "top-rear-right" => "TBR",
        "top-rear-center" => "TBC"
      }.freeze

      def initialize(server: nil, sink: nil, application_name: "shairport-2", timeout: 5.0, default_channel_layouts: nil)
        @mutex = Mutex.new
        @pump_changed = ConditionVariable.new
        @pump_stopped = false
        @sink = sink
        @default_channel_layouts = default_channel_layouts
        @timeout = timeout
        @loop = NATIVE.pa_mainloop_new
        raise AudioError.new(:allocation_failed) if @loop.null?

        begin
          @context = NATIVE.pa_context_new(NATIVE.pa_mainloop_get_api(@loop), application_name)
          raise AudioError.new(:allocation_failed) if @context.null?
          result = NATIVE.pa_context_connect(@context, server, 1, nil)
          raise AudioError.new(:pulse_connection_failed, NATIVE.pa_context_errno(@context)) if result.negative?

          await(:pulse_connection_failed) do
            state = NATIVE.pa_context_get_state(@context)
            raise AudioError.new(:pulse_connection_failed, NATIVE.pa_context_errno(@context)) if state > NATIVE::CONTEXT_READY
            state == NATIVE::CONTEXT_READY
          end
          @latency = FFI::MemoryPointer.new(:uint64)
          @latency_negative = FFI::MemoryPointer.new(:int)
          @pump_thread = Thread.new { service_mainloop }
        rescue Exception
          release
          raise
        end
      end

      def supports_output?(candidate)
        @mutex.synchronize do
          ensure_context
          spec = sample_spec(candidate.sample_rate, candidate.channels, candidate.sample_format)
          return false unless spec

          map = NATIVE::ChannelMap.new
          return false if choose_channel_map(map, candidate.channels).null?

          stream = NATIVE.pa_stream_new(@context, "Playback", spec, map)
          return false if stream.null?

          NATIVE.pa_stream_unref(stream)
          true
        end
      end

      def configure(rate:, channels:, buffer_frames:, sample_bits: nil, sample_format: nil, sync_master_volume: true,
                    channel_map: nil)
        @mutex.synchronize do
          ensure_context
          sample_format ||= { 16 => :s16_le, 32 => :s32_le }[sample_bits]
          configuration = [rate, channels, sample_format, buffer_frames, sync_master_volume, channel_map&.dup&.freeze]
          if configuration == @configuration && @stream && NATIVE.pa_stream_get_state(@stream) == NATIVE::STREAM_READY
            return @channel_names
          end
          spec = sample_spec(rate, channels, sample_format)
          raise AudioError.new(:invalid_format) unless spec && buffer_frames.positive?

          frame_bytes = channels * SAMPLE_FORMATS.fetch(sample_format).last / 8
          buffer_bytes = frame_bytes * buffer_frames
          raise AudioError.new(:invalid_format) if buffer_bytes >= UINT32_MAX

          map = NATIVE::ChannelMap.new
          selected = if channel_map
                       NATIVE.pa_channel_map_parse(map, channel_map)
                     else
                       choose_channel_map(map, channels)
                     end
          raise AudioError.new(:invalid_format) if selected.null? || map[:channels] != channels
          attrs = NATIVE::BufferAttributes.new
          attrs[:maxlength] = attrs[:minreq] = attrs[:fragsize] = UINT32_MAX
          attrs[:tlength] = buffer_bytes
          attrs[:prebuf] = 0
          flags = NATIVE::START_CORKED | NATIVE::INTERPOLATE_TIMING | NATIVE::NOT_MONOTONIC |
                  NATIVE::AUTO_TIMING_UPDATE | NATIVE::ADJUST_LATENCY
          volume = nil
          if sync_master_volume
            volume = NATIVE::Volume.new
            NATIVE.pa_cvolume_set(volume, channels, NATIVE::VOLUME_NORM)
            flags |= NATIVE::START_UNMUTED | NATIVE::RELATIVE_VOLUME
          end

          stream = NATIVE.pa_stream_new(@context, "Playback", spec, map)
          raise AudioError.new(:allocation_failed) if stream.null?

          begin
            result = NATIVE.pa_stream_connect_playback(stream, @sink, attrs, flags, volume, nil)
            raise AudioError.new(:pulse_stream_failed, result) if result.negative?

            await(:pulse_stream_failed) do
              state = NATIVE.pa_stream_get_state(stream)
              raise AudioError.new(:pulse_stream_failed, NATIVE.pa_context_errno(@context)) if state > NATIVE::STREAM_READY
              state == NATIVE::STREAM_READY
            end
            release_stream(@stream)
            @stream = stream
            stream = nil
            @rate = rate
            @frame_bytes = frame_bytes
            @queue = PcmOutputQueue.new(capacity_frames: rate, bytes_per_frame: frame_bytes)
            @channel_names = map[:map].to_a.first(channels).map do |position|
              name = NATIVE.pa_channel_position_to_string(position)
              CHANNEL_NAMES.fetch(name, name.upcase).freeze
            end.freeze
            @configuration = configuration
            @pump_changed.signal
            @channel_names
          ensure
            release_stream(stream)
          end
        end
      end

      # Accept as many whole frames as the server can currently receive.
      def write(bytes)
        @mutex.synchronize do
          ensure_stream
          raise AudioError.new(:invalid_frame) unless (bytes.bytesize % @frame_bytes).zero?

          write_available(bytes)
        end
      end

      def play(bytes)
        @mutex.synchronize do
          ensure_stream
          was_empty = @queue.occupied_bytes.zero?
          accepted = @queue.enqueue(bytes)
          pump_pcm
          @pump_changed.signal if was_empty && accepted.positive?
          accepted / @frame_bytes
        end
      end

      def poll
        @mutex.synchronize do
          service_output
        end
      end

      def queued_frames
        @mutex.synchronize { @queue&.occupied_frames || 0 }
      end

      def latency_frames
        @mutex.synchronize do
          ensure_stream
          pump
          result = NATIVE.pa_stream_get_latency(@stream, @latency, @latency_negative)
          raise AudioError.new(:pulse_latency_unavailable, result) if result.negative?

          @queue.occupied_frames + @latency.read_uint64 * @rate / 1_000_000
        end
      end

      def flush
        @mutex.synchronize do
          ensure_stream
          success_operation { |callback| NATIVE.pa_stream_flush(@stream, callback, nil) }
          cork(true)
          @queue.clear
        end
      end

      def drain
        @mutex.synchronize do
          ensure_stream
          await(:pulse_write_failed) do
            pump_pcm
            @queue.occupied_frames.zero?
          end
          cork(false)
          success_operation { |callback| NATIVE.pa_stream_drain(@stream, callback, nil) }
        end
      end

      def sink_volume
        @mutex.synchronize do
          ensure_context
          read_sink_volume
        end
      end

      def set_sink_volume(unit_level:, muted:)
        unless unit_level.nil? || (0.0..1.0).cover?(unit_level)
          raise AudioError.new(:invalid_volume)
        end
        @mutex.synchronize do
          ensure_context
          state = read_sink_volume
          if !muted && !unit_level.nil?
            target = (unit_level * NATIVE::VOLUME_NORM).round
            if target != state.values.max
              volume = NATIVE::Volume.new
              volume[:channels] = state.values.length
              state.values.each_with_index { |value, index| volume[:values][index] = value }
              NATIVE.pa_cvolume_scale(volume, target)
              success_operation do |callback|
                NATIVE.pa_context_set_sink_volume_by_index(@context, state.index, volume, callback, nil)
              end
            end
          end
          unless state.muted == muted
            success_operation do |callback|
              NATIVE.pa_context_set_sink_mute_by_index(@context, state.index, muted ? 1 : 0, callback, nil)
            end
          end
        end
      end

      def subscribe_volume
        @mutex.synchronize do
          ensure_context
          @subscription = proc do |_context, event, _index, _userdata|
            @volume_changed = true if [0, 7].include?(event & 0x0f)
          end
          NATIVE.pa_context_set_subscribe_callback(@context, @subscription, nil)
          success_operation { |callback| NATIVE.pa_context_subscribe(@context, 0x81, callback, nil) }
          @last_volume = read_sink_volume
        end
      end

      # Consume a notification only for a changed state on the selected sink.
      def poll_volume_change
        @mutex.synchronize do
          ensure_context
          pump
          return unless @volume_changed

          @volume_changed = false
          current = read_sink_volume
          return if current == @last_volume

          @last_volume = current
        end
      end

      def close
        thread = @mutex.synchronize do
          @pump_stopped = true
          @pump_changed.signal
          release
          @pump_thread
        end
        thread&.join
        nil
      end

      private

      def service_mainloop
        @mutex.synchronize do
          until @pump_stopped
            service_output
            active = @stream && (@queue.occupied_bytes.positive? || NATIVE.pa_stream_is_corked(@stream).zero?)
            @pump_changed.wait(@mutex, active ? 0.002 : 0.020)
          end
        rescue AudioError => error
          @pump_failure = error
        end
      end

      def service_output
        if @stream && @queue.occupied_bytes.positive?
          pump_pcm
        else
          ensure_context
          pump
        end
      end

      def pump_pcm
        ensure_stream
        writable = writable_bytes
        return 0 if writable < @frame_bytes || @queue.occupied_bytes.zero?

        bytes = @queue.copy_to(writable)
        written = write_bytes(bytes, bytes.bytesize)
        @queue.consume(written * @frame_bytes)
        written
      end

      def write_available(bytes)
        length = [writable_bytes, bytes.bytesize].min
        length -= length % @frame_bytes
        write_bytes(bytes, length)
      end

      def writable_bytes
        pump
        writable = NATIVE.pa_stream_writable_size(@stream)
        raise AudioError.new(:pulse_stream_failed) if writable == SIZE_MAX

        writable
      end

      def write_bytes(bytes, length)
        return 0 if length.zero?

        result = NATIVE.pa_stream_write(@stream, bytes, length, nil, 0, 0)
        raise AudioError.new(:pulse_write_failed, result) if result.negative?
        if NATIVE.pa_stream_is_corked(@stream).positive?
          cork(false)
          @pump_changed.signal
        end
        length / @frame_bytes
      end

      def sample_spec(rate, channels, format)
        return unless SAMPLE_FORMATS.key?(format) && (1..UINT32_MAX).cover?(rate) && (1..8).cover?(channels)

        spec = NATIVE::SampleSpec.new
        spec[:format] = NATIVE.pa_parse_sample_format(SAMPLE_FORMATS.fetch(format).first)
        spec[:rate] = rate
        spec[:channels] = channels
        spec unless NATIVE.pa_sample_spec_valid(spec).zero?
      end

      def choose_channel_map(map, channels)
        selected = if @default_channel_layouts.nil? || @default_channel_layouts.casecmp?("alsa")
                     NATIVE.pa_channel_map_init_auto(map, channels, 1)
                   else
                     FFI::Pointer::NULL
                   end
        selected = NATIVE.pa_channel_map_init_auto(map, channels, 0) if selected.null?
        selected = NATIVE.pa_channel_map_init_extend(map, channels, 0) if selected.null?
        selected
      end

      def ensure_context
        raise @pump_failure if @pump_failure

        unless @context && !@context.null? && NATIVE.pa_context_get_state(@context) == NATIVE::CONTEXT_READY
          raise AudioError.new(:pulse_connection_failed)
        end
      end

      def ensure_stream
        ensure_context
        unless @stream && NATIVE.pa_stream_get_state(@stream) == NATIVE::STREAM_READY
          raise AudioError.new(:pulse_stream_failed)
        end
      end

      def pump
        result = NATIVE.pa_mainloop_iterate(@loop, 0, nil)
        raise AudioError.new(:pulse_mainloop_failed, result) if result.negative?
      end

      def await(error_kind)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @timeout
        until yield
          raise AudioError.new(error_kind) if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          pump
          sleep(0.001)
        end
      end

      def wait_operation(operation)
        raise AudioError.new(:pulse_operation_failed) if operation.null?

        begin
          await(:pulse_operation_failed) do
            ensure_context
            NATIVE.pa_operation_get_state(operation) != NATIVE::OPERATION_RUNNING
          end
          unless NATIVE.pa_operation_get_state(operation) == NATIVE::OPERATION_DONE
            raise AudioError.new(:pulse_operation_failed)
          end
        ensure
          NATIVE.pa_operation_cancel(operation) if NATIVE.pa_operation_get_state(operation) == NATIVE::OPERATION_RUNNING
          NATIVE.pa_operation_unref(operation)
        end
      end

      def success_operation
        success = false
        callback = proc { |_owner, completed, _userdata| success = !completed.zero? }
        wait_operation(yield callback)
        raise AudioError.new(:pulse_operation_failed) unless success
      end

      def cork(corked)
        success_operation { |callback| NATIVE.pa_stream_cork(@stream, corked ? 1 : 0, callback, nil) }
      end

      def read_sink_volume
        state = nil
        callback = proc do |_context, info, eol, _userdata|
          if eol.zero? && !info.null?
            sink_info = NATIVE::SinkInfo.new(info)
            volume = sink_info[:volume]
            unless NATIVE.pa_cvolume_valid(volume).zero?
              values = volume[:values].to_a.first(volume[:channels]).freeze
              state = SinkVolume.new(sink_info[:index], values, !sink_info[:mute].zero?)
            end
          end
        end
        index = @sink && @stream && NATIVE.pa_stream_get_device_index(@stream)
        operation = if index && index != NATIVE::INVALID_INDEX
                      NATIVE.pa_context_get_sink_info_by_index(@context, index, callback, nil)
                    else
                      NATIVE.pa_context_get_sink_info_by_name(@context, @sink || default_sink, callback, nil)
                    end
        wait_operation(operation)
        state || raise(AudioError.new(:pulse_sink_unavailable))
      end

      def default_sink
        name = nil
        callback = proc do |_context, info, _userdata|
          unless info.null?
            pointer = NATIVE::ServerInfo.new(info)[:default_sink_name]
            name = pointer.read_string unless pointer.null?
          end
        end
        wait_operation(NATIVE.pa_context_get_server_info(@context, callback, nil))
        name || raise(AudioError.new(:pulse_sink_unavailable))
      end

      def release_stream(stream)
        return unless stream && !stream.null?

        NATIVE.pa_stream_disconnect(stream)
        NATIVE.pa_stream_unref(stream)
      end

      def release
        release_stream(@stream)
        @stream = @configuration = @queue = nil
        if @context && !@context.null?
          NATIVE.pa_context_set_subscribe_callback(@context, nil, nil)
          NATIVE.pa_context_disconnect(@context)
          NATIVE.pa_context_unref(@context)
          @context = nil
        end
        if @loop && !@loop.null?
          NATIVE.pa_mainloop_free(@loop)
          @loop = nil
        end
        @latency&.free
        @latency_negative&.free
        @latency = @latency_negative = nil
        @subscription = nil
      end
    end
  end
end
