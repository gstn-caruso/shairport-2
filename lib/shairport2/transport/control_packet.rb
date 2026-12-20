require_relative "../timing/rtp_arithmetic"

module Shairport2
  module Transport
    ControlLatencyResult = Data.define(:stream, :source, :total, :warn_and_zero)

    module ControlLatency
      INT32_RANGE = (-(1 << 31)..(1 << 31) - 1)

      def self.calculate(first, second, rate, backend_buffer_seconds, shared_offset_seconds, warning_issued)
        stream = Timing::RtpArithmetic.timestamp_difference(second, first)
        buffer = truncated_frames(backend_buffer_seconds, rate)
        offset = truncated_frames(shared_offset_seconds, rate)
        return unless buffer && offset

        source = stream + 11_025 - buffer
        total = source + offset
        return unless INT32_RANGE.cover?(source) && INT32_RANGE.cover?(total)

        warning = total <= 0 && !warning_issued
        ControlLatencyResult.new(stream, source, warning ? source : total, warning)
      end

      def self.truncated_frames(seconds, rate)
        frames = seconds * rate
        return unless frames.finite?

        truncated = frames.to_i
        truncated if INT32_RANGE.cover?(truncated)
      end
      private_class_method :truncated_frames
    end

    ControlLiveSettings = Data.define(:realtime, :input_rate, :backend_buffer_seconds,
                                      :shared_offset_seconds, :warning_issued, :drop_fraction)
    ControlEffect = Data.define(:kind, :details) do
      def self.build(kind, **details)
        new(kind, details.freeze)
      end
    end

    class ControlPacketCoordinator
      def initialize(start_ns:, random: -> { Random.rand })
        @start_ns = start_ns
        @random = random
        @initialized = false
        @packet_count = 0
      end

      def handle(bytes, settings:, now_ns:, error_code: 0)
        effects = []
        unless @initialized
          @initialized = true
          @packet_count = 0
          effects << ControlEffect.build(:initialized)
        end
        if error_code != 0
          if [Errno::EAGAIN::Errno, Errno::EWOULDBLOCK::Errno].include?(error_code)
            if settings.realtime
              @packet_count = 0
              effects << ControlEffect.build(:reset_anchor)
            end
          else
            effects << ControlEffect.build(:error, error_code: error_code)
          end
          return effects.freeze
        end
        if bytes.bytesize < 28
          effects << ControlEffect.build(:malformed, length: bytes.bytesize)
          return effects.freeze
        end

        elapsed = Timing::RtpArithmetic.time_difference(now_ns, @start_ns)
        sentinel = (bytes.getbyte(0) & 0x10) != 0
        if elapsed < 2_000_000 && !sentinel
          effects << ControlEffect.build(:stale, elapsed_ns: elapsed)
          return effects.freeze
        end
        @packet_count = (@packet_count + 1) & ((1 << 64) - 1)
        effects << ControlEffect.build(:first_sentinel, sentinel: sentinel) if @packet_count == 1
        return effects.freeze if @packet_count.zero?

        if !settings.drop_fraction.zero? && !(@random.call > settings.drop_fraction)
          effects << ControlEffect.build(:diagnostic_drop)
          return effects.freeze
        end
        effects << ControlEffect.build(:capture_peer_if_absent)
        case bytes.getbyte(1)
        when 0xd7 then anchor_effects(effects, bytes, settings)
        when 0xd6 then effects << ControlEffect.build(:retransmit, bytes: bytes.byteslice(6..).freeze)
        else effects << ControlEffect.build(:unknown, bytes: bytes.dup.freeze)
        end
        effects.freeze
      end

      private

      def anchor_effects(effects, bytes, settings)
        first, time_ns, second, clock_id = bytes.byteslice(4, 24).unpack("NQ>NQ>")
        stream = Timing::RtpArithmetic.timestamp_difference(second, first)
        effects << ControlEffect.build(:unexpected_latency, stream: stream) if stream != 77_175
        latency = ControlLatency.calculate(first, second, settings.input_rate, settings.backend_buffer_seconds,
                                           settings.shared_offset_seconds, settings.warning_issued)
        unless latency
          effects << ControlEffect.build(:invalid_latency)
          return
        end
        effects << ControlEffect.build(:warn_and_zero_shared_offset, stream: stream) if latency.warn_and_zero
        effects << ControlEffect.build(:set_latency, latency: latency.total)
        effects << ControlEffect.build(:set_anchor, anchor_frame: Timing::RtpArithmetic.wrap_timestamp(first - 11_025),
                                     clock_id: clock_id, time_ns: time_ns)
      end
    end
  end
end
