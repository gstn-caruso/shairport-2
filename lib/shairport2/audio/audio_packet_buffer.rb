require_relative "queued_audio_packet"
require_relative "retransmission_planner"
require_relative "../timing/rtp_arithmetic"

module Shairport2
  module Audio
    MissingAudioPacket = Data.define(:sequence)

    class AudioPacketBuffer
      CAPACITY = 1024
      Arithmetic = Timing::RtpArithmetic
      Admission = Data.define(:kind, :samples, :revision, :resend_ranges)
      Front = Data.define(:packet, :revision, :sample_format)
      FlushEffect = Data.define(:id, :flush_output, :reset_timing, :complete, :discarded)
      FlushRequest = Struct.new(:id, :timestamp, :delivered)

      def initialize
        @mutex = Mutex.new
        @changed = ConditionVariable.new
        @planner = RetransmissionPlanner.new
        @revision = @next_flush_id = 0
        reset_window
      end

      # Factories and the optional admission observer run while the buffer is
      # locked. They must not reenter it. A failed factory preserves the window.
      def accept(sequence, now:, policy: RetryPolicy.new, observe: nil, &factory)
        @mutex.synchronize do
          kind = classify_arrival(sequence)
          if [:too_late, :duplicate].include?(kind)
            observe&.call(kind)
            return Admission.new(kind, 0, @revision, due_under_lock(now, policy))
          end

          packet = factory.call
          samples = packet.samples_decoded
          observe&.call(kind)
          make_room(sequence, now, kind)
          @entries[sequence] = packet
          @planner.resolve(sequence)
          @write = Arithmetic.wrap_sequence(sequence + 1) unless kind == :late
          advance_revision
          Admission.new(kind, samples, @revision, due_under_lock(now, policy))
        end
      end

      def front
        @mutex.synchronize do
          return if empty?

          packet = @entries.fetch(@read)
          if packet
            Front.new(packet.metadata, @revision, packet.sample_format_for_conversion)
          else
            Front.new(AudioPacketMetadata.new(@read, 0, 0, 0, 0, false), @revision, nil)
          end
        end
      end

      def take_front_if(revision)
        @mutex.synchronize do
          return if revision != @revision || empty?

          packet = @entries.fetch(@read) || MissingAudioPacket.new(@read)
          discard_front
          advance_revision
          packet
        end
      end

      def reset
        @mutex.synchronize do
          reset_window
          @flush = nil
          advance_revision
        end
      end

      def occupancy
        @mutex.synchronize { window_size }
      end

      def revision
        @mutex.synchronize { @revision }
      end

      def wait_for_change(revision, deadline_monotonic:)
        @mutex.synchronize do
          while revision == @revision
            remaining = deadline_monotonic - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            return false unless remaining.positive?

            @changed.wait(@mutex, remaining)
          end
          true
        end
      end

      def request_flush(timestamp)
        @mutex.synchronize do
          @next_flush_id += 1
          @flush = FlushRequest.new(@next_flush_id, timestamp, false)
          advance_revision
          @flush.id
        end
      end

      def apply_flush
        @mutex.synchronize do
          return FlushEffect.new(0, false, false, false, 0) unless @flush

          id = @flush.id
          output = !@flush.delivered
          @flush.delivered = true
          if @flush.timestamp.zero?
            discarded = window_size
            reset_window
            @flush = nil
            advance_revision
            return FlushEffect.new(id, output, true, true, discarded)
          end

          discarded = 0
          while !empty?
            packet = @entries.fetch(@read)
            unless packet
              advance_revision if discarded.positive?
              return FlushEffect.new(id, output, false, false, discarded)
            end
            if packet.trim_before(@flush.timestamp)
              @flush = nil
              advance_revision
              return FlushEffect.new(id, output, false, true, discarded)
            end
            metadata = packet.metadata
            reached_boundary = @flush.timestamp == Arithmetic.wrap_timestamp(metadata.timestamp + metadata.frames)
            discard_front
            discarded += 1
            @flush = nil if empty? && reached_boundary
          end
          if discarded.positive?
            reset_window
            advance_revision
          end
          FlushEffect.new(id, output, discarded.positive?, @flush.nil?, discarded)
        end
      end

      def discard_packets_starting_before(timestamp)
        @mutex.synchronize do
          discarded = 0
          while !empty?
            packet = @entries.fetch(@read)
            break if packet && !packet.starts_before?(timestamp)

            discard_front
            discarded += 1
          end
          advance_revision if discarded.positive?
          discarded
        end
      end

      def due(now, policy)
        @mutex.synchronize { due_under_lock(now, policy) }
      end

      private

      def classify_arrival(sequence)
        return :first unless @synced

        ahead = Arithmetic.sequence_difference(sequence, @write)
        if ahead.negative?
          return :too_late unless @entries.key?(sequence)

          return @entries[sequence] ? :duplicate : :late
        end
        return :overflow if window_size + ahead + 1 > CAPACITY

        ahead.zero? ? :in_order : :ahead
      end

      def make_room(sequence, now, kind)
        reset_window if kind == :overflow
        if [:first, :overflow].include?(kind)
          @read = @write = sequence
          @synced = true
        end
        return if kind == :late

        missing = @write
        until missing == sequence
          @entries[missing] = nil
          @planner.note_missing(missing, now)
          missing = Arithmetic.wrap_sequence(missing + 1)
        end
      end

      def window_size
        @synced ? Arithmetic.sequence_distance(@write, @read) : 0
      end

      def empty?
        !@synced || @read == @write
      end

      def discard_front
        @entries.delete(@read)
        @planner.resolve(@read)
        @read = Arithmetic.wrap_sequence(@read + 1)
      end

      def reset_window
        @entries = {}
        @read = @write = 0
        @synced = false
        @planner.reset
      end

      def due_under_lock(now, policy)
        @planner.due(now, policy, first: @read, end_sequence: @write)
      end

      def advance_revision
        @revision += 1
        @changed.broadcast
      end
    end
  end
end
