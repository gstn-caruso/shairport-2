require_relative "playback_statistics"

module Shairport2
  module Monitoring
    class StatisticsFormatter
      HEADERS = ["Av Sync Error (ms)", "Net Sync PPM", "All Sync PPM", "Av Sync Window (ms)", "    Packets",
                 "Missing", "  Late", "Too Late", "Resend Reqs", "Min DAC Queue", "Min Buffers", "Max Buffers",
                 "Min Buffer Size", "Nominal FPS", "Received FPS", "Output FPS (r)", "Output FPS (c)"].freeze
      # 0 excludes a column, 1 includes it at debug verbosity, and 2 always
      # includes it for the selected stream and output-delay profile.
      COLUMNS = {
        [:realtime, true] => [2, 1, 2, 2, 0, 2, 1, 1, 2, 1, 1, 1, 0, 0, 1, 2, 2],
        [:realtime, false] => [0, 0, 0, 0, 0, 2, 1, 1, 2, 0, 1, 1, 0, 0, 1, 0, 0],
        [:buffered, true] => [2, 2, 2, 1, 0, 0, 0, 0, 0, 1, 1, 0, 1, 0, 0, 2, 2],
        [:buffered, false] => [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0]
      }.freeze

      def initialize(stream:, has_delay:, has_backend_stats:, debug_enabled:)
        selection = COLUMNS.fetch([stream, has_delay])
        @columns = selection.each_index.select do |index|
          (index < 15 || (has_delay && has_backend_stats)) &&
            (selection[index] == 2 || (selection[index] == 1 && debug_enabled))
        end
      end

      def header
        @columns.map { |index| HEADERS[index] }.join(" | ")
      end

      def row(snapshot)
        columns = [format("%18.2f", snapshot.average_sync_error_ms), format("%12.1f", snapshot.corrections_ppm),
                   format("%12.1f", snapshot.absolute_corrections_ppm), format("%19.2f", snapshot.average_window_ms),
                   format("%11d", snapshot.play_number), format("%7d", snapshot.missing), format("%6d", snapshot.late),
                   format("%8d", snapshot.too_late), format("%11d", snapshot.resends),
                   snapshot.minimum_dac_queue == (1 << 64) - 1 ? "          n/a" : format("%13d", snapshot.minimum_dac_queue),
                   format("%11d", uint32(snapshot.minimum_buffer_occupancy)), format("%11d", uint32(snapshot.maximum_buffer_occupancy)),
                   buffered_bytes(snapshot.minimum_buffered_bytes), format("%11.2f", 0.0), format("%12.2f", snapshot.input_frames_per_second),
                   output_rate(snapshot, snapshot.raw_output_frames_per_second), output_rate(snapshot, snapshot.corrected_output_frames_per_second)]
        @columns.map { |index| columns[index] }.join("   ")
      end

      def session(connection, summary)
        seconds = summary.elapsed_seconds
        text = format("Connection %d: Playback stopped. Total playing time %02d:%02d:%02d.", connection, seconds / 3600, seconds / 60 % 60, seconds % 60)
        if summary.output_rate_available
          text += format(" Output: %.2f (raw), %.2f (corrected) frames per second.", summary.raw_output_frames_per_second,
                         summary.corrected_output_frames_per_second)
        end
        text
      end

      private

      def uint32(value)
        value & 0xffffffff
      end

      def buffered_bytes(bytes)
        bytes > 10 * 1024 ? format("%14dk", uint32(bytes / 1024)) : format("%15d", uint32(bytes))
      end

      def output_rate(snapshot, rate)
        snapshot.output_rate_available ? format("%14.2f", rate) : "           N/A"
      end
    end
  end
end
