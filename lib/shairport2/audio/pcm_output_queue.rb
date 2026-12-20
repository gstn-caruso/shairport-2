module Shairport2
  module Audio
    class PcmOutputQueue
      attr_reader :occupied_bytes

      def initialize(capacity_frames: 0, bytes_per_frame: 0)
        raise ArgumentError, "Negative queue shape" if capacity_frames.negative? || bytes_per_frame.negative?

        @buffer = "\0".b * (capacity_frames * bytes_per_frame)
        @frame_bytes = bytes_per_frame
        clear
      end

      def enqueue(pcm)
        bytes = whole_frames([pcm.bytesize, @buffer.bytesize - @occupied_bytes].min)
        return 0 if bytes.zero?

        offset = (@read_offset + @occupied_bytes) % @buffer.bytesize
        first = [bytes, @buffer.bytesize - offset].min
        @buffer[offset, first] = pcm.byteslice(0, first).force_encoding(Encoding::BINARY)
        if bytes > first
          @buffer[0, bytes - first] = pcm.byteslice(first, bytes - first).force_encoding(Encoding::BINARY)
        end
        @occupied_bytes += bytes
        bytes
      end

      def copy_to(maximum_bytes)
        bytes = whole_frames([maximum_bytes, @occupied_bytes].min)
        return "".b if bytes.zero?

        first = [bytes, @buffer.bytesize - @read_offset].min
        result = @buffer.byteslice(@read_offset, first)
        result << @buffer.byteslice(0, bytes - first) if bytes > first
        result
      end

      def consume(bytes)
        bytes = whole_frames([bytes, @occupied_bytes].min)
        return if bytes.zero?

        @read_offset = (@read_offset + bytes) % @buffer.bytesize
        @occupied_bytes -= bytes
      end

      def occupied_frames
        @frame_bytes.zero? ? 0 : @occupied_bytes / @frame_bytes
      end

      def clear
        @read_offset = @occupied_bytes = 0
      end

      private

      def whole_frames(bytes)
        return 0 if @frame_bytes.zero? || bytes <= 0

        bytes - bytes % @frame_bytes
      end
    end
  end
end
