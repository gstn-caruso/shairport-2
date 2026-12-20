module Shairport2
  module Monitoring
    class ActivityMonitor
      def initialize(timeout:, hooks:, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) })
        @timeout = timeout
        @hooks = hooks
        @clock = clock
        @mutex = Mutex.new
        @effects = Mutex.new
        @lifecycle = Mutex.new
        @changed = ConditionVariable.new
        @status = :inactive
        @worker = Thread.new { wait_for_inactivity }
      end

      def signify(active, hooks: @hooks)
        @effects.synchronize do
          effect = @mutex.synchronize do
            return if @closed

            action = nil
            if active
              action = :activate if @status == :inactive
              @status = :active
            elsif @status == :active
              if @timeout.zero?
                @status = :inactive
                action = :deactivate
              else
                @status = :timing_out
                @deadline = @clock.call + @timeout
              end
            end
            @changed.broadcast
            action
          end
          hooks.before_active if effect == :activate
          hooks.after_active if effect == :deactivate
        end
      end

      def status
        @mutex.synchronize { @status }
      end

      def close
        @lifecycle.synchronize do
          @mutex.synchronize do
            return if @closed

            @closed = true
            @changed.broadcast
          end
          @worker.join
          @effects.synchronize do
            deactivate = @mutex.synchronize do
              active = @status != :inactive
              @status = :inactive
              active
            end
            @hooks.after_active if deactivate
          end
        end
      end

      private

      def wait_for_inactivity
        while @mutex.synchronize { wait_for_deadline }
          @effects.synchronize do
            expired = @mutex.synchronize do
              next false if @closed || @status != :timing_out || @deadline > @clock.call

              @status = :inactive
              true
            end
            @hooks.after_active(blocking: false) if expired
          end
        end
      end

      def wait_for_deadline
        until @closed
          if @status == :timing_out
            remaining = @deadline - @clock.call
            return true unless remaining.positive?

            @changed.wait(@mutex, remaining)
          else
            @changed.wait(@mutex)
          end
        end
        false
      end
    end
  end
end
