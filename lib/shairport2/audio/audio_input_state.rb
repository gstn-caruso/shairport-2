module Shairport2
  module Audio
    class AudioInputState
      def initialize
        @mutex = Mutex.new
        @sample_rate = @frames_per_packet = 0
        @decoded_format_valid = false
      end

      def sample_rate
        @mutex.synchronize { @sample_rate }
      end

      def frames_per_packet
        @mutex.synchronize { @frames_per_packet }
      end

      def decoded_format_valid?
        @mutex.synchronize { @decoded_format_valid }
      end

      def record_packet_shape(format)
        @mutex.synchronize do
          @sample_rate = format.sample_rate
          @frames_per_packet = format.frames_per_packet
        end
      end

      def record_decoded_format(format)
        @mutex.synchronize do
          @sample_rate = format.sample_rate
          @frames_per_packet = format.frames_per_packet
          @decoded_format_valid = true
        end
      end

      def set_setup_sample_rate(rate)
        @mutex.synchronize { @sample_rate = rate }
      end

      def set_setup_packet_frames(frames)
        @mutex.synchronize { @frames_per_packet = frames }
      end

      def begin_playback
        @mutex.synchronize { @frames_per_packet = 352 }
      end
    end
  end
end
