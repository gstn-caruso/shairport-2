module Shairport2
  module Monitoring
    # Format emitted runtime diagnostics and serialize their relative timestamps.
    # Callers provide ordinary messages or typed diagnostic details.
    class RuntimeDiagnostics
      WARNING_KINDS = %i[warning session_error worker_error].freeze
      DEBUG_LEVELS = { written: 3, read: 3, reply: 3, closed: 2, control_effect: 3, resend: 3,
                       sync_decision: 3, realtime_receive: 2 }.freeze

      def initialize(settings:, stderr: $stderr, clock: -> { Process.clock_gettime(Process::CLOCK_REALTIME, :nanosecond) })
        @settings = settings
        @stderr = stderr
        @clock = clock
        @started = @last = @clock.call
        @mutex = Mutex.new
      end

      def call(kind, detail, location: caller_locations(1, 1).first)
        severity, message = describe(kind, detail)
        return unless message

        @mutex.synchronize do
          prefix = @settings.verbosity.positive? ? debug_prefix(location) : ""
          case severity
          when :warning then prefix += @settings.verbosity.positive? ? " *warning: " : "warning: "
          when :fatal then prefix += @settings.verbosity.positive? ? " *fatal error: " : "fatal error: "
          else prefix += " " if @settings.verbosity.positive?
          end
          @stderr.puts(prefix + message)
        end
      end

      private

      def describe(kind, detail)
        if WARNING_KINDS.include?(kind)
          [:warning, detail.to_s]
        elsif kind == :fatal
          [:fatal, detail.to_s]
        elsif kind == :notice
          [:info, detail.to_s]
        elsif kind == :statistics
          [:info, detail.to_s] if @settings.statistics_requested
        elsif kind == :output_level
          [:info, format("Output Level set to: %.2f dB.", detail)] if @settings.log_output_level
        elsif kind == :clock_diagnostic
          [:debug, detail.to_s] if @settings.verbosity >= 1
        elsif kind == :buffered_debug
          level, message = detail
          [:debug, message] if @settings.verbosity >= level
        elsif kind == :clock_status
          [:debug, detail.to_s] if @settings.verbosity >= 2
        elsif @settings.verbosity >= DEBUG_LEVELS.fetch(kind, 1)
          [:debug, "#{kind}: #{detail}"]
        end
      end

      def debug_prefix(location)
        now = @clock.call
        elapsed = (now - @started) / 1e9
        relative = (now - @last) / 1e9
        @last = now
        text = +""
        text << format("% 20.9f", elapsed) if @settings.show_elapsed_time
        text << format("% 20.9f", relative) if @settings.show_relative_time
        text << " \"#{location.path}:#{location.lineno}\"" if @settings.show_file_and_line
        text
      end
    end
  end
end
