module Shairport2
  module Monitoring
    class UnfixableError
      def initialize(configured:, hooks:, diagnostic:, stop:)
        @configured = configured
        @hooks = hooks
        @diagnostic = diagnostic
        @stop = stop
        @mutex = Mutex.new
        @reported = @failed = false
      end

      def report(reason, phase:)
        @mutex.synchronize do
          return if @reported

          @reported = true
          @failed = !@configured && phase == :preroll
        end
        if @configured
          @diagnostic.call(:warning, "An unfixable error has been detected -- output device is stalled. Executing the " \
                          '"run_this_if_an_unfixable_error_is_detected" command.') if phase == :playback
          @hooks.unfixable_error(reason)
        elsif phase == :preroll
          @diagnostic.call(:fatal, "an unrecoverable error, \"#{reason}\", has been detected.")
          @stop.call
        else
          @diagnostic.call(:warning, "An unfixable error has been detected -- output device is stalled. No " \
                          '"run_this_if_an_unfixable_error_is_detected" command provided -- nothing done.')
        end
      end

      def failed?
        @mutex.synchronize { @failed }
      end
    end
  end
end
