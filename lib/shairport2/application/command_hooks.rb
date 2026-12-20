require_relative "command_arguments"

module Shairport2
  class CommandHooks
    CANCEL_POLL_SECONDS = 0.01

    def initialize(settings, warning: ->(message) { $stderr.puts(message) }, cancelled: -> { false })
      @settings = settings
      @warning = warning
      @cancelled = cancelled
    end

    def for_session(cancelled:)
      self.class.new(@settings, warning: @warning, cancelled: -> { @cancelled.call || cancelled.call })
    end

    def before_play
      execute(@settings.before_play, blocking: @settings.wait_for_completion || @settings.start_returns_output,
              capture: @settings.start_returns_output)
    end

    def after_play
      execute_with_argument(@settings.after_play, "", blocking: @settings.wait_for_completion)
    end

    def before_active
      execute_with_argument(@settings.before_active, "", blocking: @settings.wait_for_completion)
    end

    def after_active(blocking: @settings.wait_for_completion)
      execute_with_argument(@settings.after_active, "", blocking: blocking)
    end

    def volume_changed(volume)
      command = @settings.volume_change
      return unless command

      execute("#{command} #{format('%f', volume).downcase}", blocking: @settings.wait_for_completion)
    end

    def unfixable_error(reason)
      execute_with_argument(@settings.unfixable_error, reason, blocking: true)
    end

    private

    def execute_with_argument(command, argument, blocking:)
      return unless command

      execute("#{command} #{argument}".byteslice(0, 2047), blocking: blocking)
    end

    def execute(command, blocking:, capture: false)
      return unless command

      arguments = CommandArguments.parse(command)
      executable = arguments.first
      # execv does not search PATH; Process.spawn normally does for bare names.
      path = executable.include?("/") ? executable : "./#{executable}"
      reader, writer = IO.pipe if capture
      options = capture ? { out: writer } : {}
      pid = Process.spawn([path, executable], *arguments.drop(1), **options)
      if capture
        writer.close
        output = capture_output(reader)
        return if @cancelled.call
      end
      if blocking
        return unless wait_for_child(pid)
      else
        Process.detach(pid)
      end
      pid = nil
      capture ? output.delete_suffix("\n") : nil
    rescue ArgumentError, SystemCallError
      @warning.call("Execution of command \"#{command}\" failed to start")
      nil
    ensure
      reader&.close unless reader&.closed?
      writer&.close unless writer&.closed?
      if pid
        begin
          Process.detach(pid)
        rescue Errno::ECHILD
          nil
        end
      end
    end

    def capture_output(reader)
      output = +"".b
      until @cancelled.call
        chunk = reader.read_nonblock(4096, exception: false)
        break if chunk.nil?

        if chunk == :wait_readable
          IO.select([reader], nil, nil, CANCEL_POLL_SECONDS)
        elsif output.bytesize < 255
          output << chunk.byteslice(0, 255 - output.bytesize)
        end
      end
      output
    end

    def wait_for_child(pid)
      until @cancelled.call
        return true if Process.waitpid(pid, Process::WNOHANG)

        sleep CANCEL_POLL_SECONDS
      end
      false
    end
  end
end
