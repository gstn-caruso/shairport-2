require_relative "companion_runtime"
require_relative "../native/realtime_scheduler"

module Shairport2
  module Timing
    class CompanionApplication
      HELP = <<~TEXT.freeze
        Usage: shairport-2-nqptp [options]
          -V, --version  Print version
          -h, --help     Print help
          -v/-vv/-vvv    Increase logging verbosity
      TEXT

      def initialize(version:, out: $stdout, err: $stderr,
                     runtime: ->(logger) { CompanionRuntime.new(logger: logger) },
                     realtime: -> { Native::RealtimeScheduler.enable(5) })
        @version = version
        @out = out
        @err = err
        @runtime = runtime
        @realtime = realtime
      end

      def run(arguments)
        verbosity = 0
        arguments.each do |argument|
          case argument
          when "-V", "--version"
            @out.puts("shairport-2-nqptp #{@version}; NQPTP 1.2.8; Shared Memory Interface smi#{SharedClockMemory::VERSION}")
            return 0
          when "-h", "--help"
            @out.print(HELP)
            return 0
          when "-v", "-vv", "-vvv"
            verbosity = argument.length - 1
          else
            @err.puts("Unknown argument: #{argument}")
            return 1
          end
        end
        run_daemon(verbosity)
      rescue StandardError => error
        @err.puts("shairport-2-nqptp: #{error.message}")
        1
      end

      private

      def run_daemon(verbosity)
        stopping = false
        previous = %w[INT TERM].to_h do |signal|
          [signal, Signal.trap(signal) { stopping = true }]
        end
        logger = ->(level, message) { @err.puts(message) if verbosity >= level }
        runtime = @runtime.call(logger)
        begin
          @realtime.call
        rescue SystemCallError => error
          logger.call(1, "Realtime scheduling unavailable: #{error.message}")
        end
        runtime.run(stop: -> { stopping })
        0
      ensure
        begin
          runtime&.close
        ensure
          previous&.each { |signal, handler| Signal.trap(signal, handler) }
        end
      end
    end
  end
end
