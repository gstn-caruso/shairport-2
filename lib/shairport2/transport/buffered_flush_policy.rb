module Shairport2
  module Transport
    BufferedFlushEvent = Data.define(:kind, :sequence, :timestamp, :from_sequence, :from_timestamp,
                                     :until_sequence, :until_timestamp, :immediate_was_active)
    BufferedFlushDecision = Data.define(:discard_current, :events)

    class BufferedFlushPolicy
      CAPACITY = 10
      SEQUENCE_MASK = 0x7fffff
      Request = Struct.new(:from_sequence, :from_timestamp, :until_sequence, :until_timestamp, :active)

      def initialize
        @mutex = Mutex.new
        reset_for_buffered_receiver
      end

      def request_immediate(until_sequence:, until_timestamp:)
        @mutex.synchronize do
          @immediate = Request.new(0, 0, until_sequence & SEQUENCE_MASK, until_timestamp, false)
        end
      end

      def request_deferred(from_sequence:, from_timestamp:, until_sequence:, until_timestamp:)
        @mutex.synchronize do
          index = @deferred.index(nil)
          return false unless index

          @deferred[index] = Request.new(from_sequence & SEQUENCE_MASK, from_timestamp,
                                         until_sequence & SEQUENCE_MASK, until_timestamp, false)
          true
        end
      end

      def evaluate(ever_read_block, sequence, timestamp)
        @mutex.synchronize do
          events = []
          discard = false
          sequence &= SEQUENCE_MASK
          if ever_read_block && @immediate
            discard = evaluate_immediate(sequence, timestamp, events)
          end
          @deferred.each_with_index do |request, index|
            next unless request

            if request.from_sequence == sequence && request.until_sequence != sequence
              append(events, :deferred_activated, request, sequence, timestamp)
              request.active = true
              discard = true
            end
            if request.until_sequence == sequence
              append(events, :deferred_completed, request, sequence, timestamp)
              @deferred[index] = nil
            elsif difference(sequence, request.until_sequence).positive?
              append(events, :deferred_overrun, request, sequence, timestamp)
              @deferred[index] = nil
            elsif request.active
              append(events, :deferred_discard, request, sequence, timestamp)
              discard = true
            end
          end
          BufferedFlushDecision.new(discard, events.freeze)
        end
      end

      def reset_for_buffered_receiver
        @mutex.synchronize do
          @immediate = nil
          @immediate_diagnostic_active = false
          @deferred = Array.new(CAPACITY)
        end
      end

      def clear_deferred_for_playback
        @mutex.synchronize { @deferred = Array.new(CAPACITY) }
      end

      private

      def evaluate_immediate(sequence, timestamp, events)
        append(events, :immediate_started, @immediate, sequence, timestamp) unless @immediate_diagnostic_active
        delta = difference(sequence, @immediate.until_sequence)
        append(events, :immediate_overrun, @immediate, sequence, timestamp) if delta.positive?
        if delta >= 0
          append(events, :immediate_completed, @immediate, sequence, timestamp)
          @immediate = nil
          @immediate_diagnostic_active = false
          @deferred.each do |request|
            if request && !request.active
              append(events, :deferred_cancelled, request, sequence, timestamp)
            end
          end
          @deferred = Array.new(CAPACITY)
          false
        else
          append(events, :immediate_discard, @immediate, sequence, timestamp)
          @immediate_diagnostic_active = true
          true
        end
      end

      def append(events, kind, request, sequence, timestamp)
        events << BufferedFlushEvent.new(kind, sequence, timestamp, request.from_sequence,
          request.from_timestamp, request.until_sequence, request.until_timestamp, @immediate_diagnostic_active)
      end

      def difference(left, right)
        value = (left - right) & SEQUENCE_MASK
        value >= (1 << 22) ? value - (1 << 23) : value
      end
    end
  end
end
