module Shairport2
  module Transport
    ByteQueueResult = Data.define(:status, :count, :remaining, :error_code, :bytes)

    # Callers serialize complete append operations and complete read operations
    # on their respective sides. Each side may block on the other.
    class BoundedByteQueue
      def initialize(capacity)
        raise ArgumentError, "Byte queue capacity must be positive" unless capacity.positive?

        @capacity = capacity
        @buffer = "\0".b * capacity
        @read = @write = @occupied = 0
        @status = :complete
        @error_code = 0
        @mutex = Mutex.new
        @readable = ConditionVariable.new
        @writable = ConditionVariable.new
      end

      def append(bytes)
        @mutex.synchronize do
          accepted = 0
          while accepted < bytes.bytesize
            @writable.wait(@mutex) while @occupied == @capacity && @status == :complete
            unless @status == :complete
              return ByteQueueResult.new(@status, accepted, @occupied, @error_code, nil)
            end
            count = [bytes.bytesize - accepted, @capacity - @occupied, @capacity - @write].min
            @buffer[@write, count] = bytes.byteslice(accepted, count).b
            @write = (@write + count) % @capacity
            @occupied += count
            accepted += count
            @readable.broadcast
          end
          ByteQueueResult.new(:complete, accepted, @occupied, 0, nil)
        end
      end

      def read_exact(length)
        raise ArgumentError, "Invalid byte count" if length.negative?

        @mutex.synchronize do
          bytes = "".b
          while bytes.bytesize < length
            @readable.wait(@mutex) while @occupied.zero? && @status == :complete
            if @occupied.zero?
              return ByteQueueResult.new(@status, bytes.bytesize, 0, @error_code, bytes.freeze)
            end
            count = [length - bytes.bytesize, @occupied, @capacity - @read].min
            bytes << @buffer.byteslice(@read, count)
            @read = (@read + count) % @capacity
            @occupied -= count
            @writable.broadcast
          end
          ByteQueueResult.new(:complete, bytes.bytesize, @occupied, 0, bytes.freeze)
        end
      end

      def finish
        terminate(:end_of_stream, 0)
      end

      def fail(error_code)
        terminate(:error, error_code)
      end

      def stop
        @mutex.synchronize do
          @status = :stopped
          @error_code = 0
          @occupied = 0
          @readable.broadcast
          @writable.broadcast
        end
      end

      private

      def terminate(status, error)
        @mutex.synchronize do
          if @status == :complete
            @status = status
            @error_code = error
          end
          @readable.broadcast
          @writable.broadcast
        end
      end
    end
  end
end
