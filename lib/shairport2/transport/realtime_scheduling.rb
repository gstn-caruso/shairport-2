require_relative "../native/realtime_scheduler"

module Shairport2
  module Transport
    # Scheduling is best effort for the receiver's two latency-sensitive
    # workers. The notice is emitted once across all sessions in this process.
    class RealtimeScheduling
      def initialize(scheduler: Native::RealtimeScheduler.method(:enable))
        @scheduler = scheduler
        @mutex = Mutex.new
        @reported_failure = false
      end

      def enable(priority, name:, diagnostic:)
        @scheduler.call(priority)
      rescue SystemCallError
        return unless diagnostic

        @mutex.synchronize do
          unless @reported_failure
            @reported_failure = true
            diagnostic&.call(:notice, "Can not set realtime properties of thread \"#{name.byteslice(0, 15)}\".")
          end
        end
      end
    end
  end
end
