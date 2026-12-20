module Shairport2
  module Timing
    class SharedRtpTimingSettings
      def initialize(initial_offset_seconds)
        @offset_seconds = initial_offset_seconds
        @mutex = Mutex.new
      end

      def offset_seconds
        @mutex.synchronize { @offset_seconds }
      end

      def disable_for_insufficient_latency
        @mutex.synchronize { @offset_seconds = 0.0 }
      end
    end
  end
end
