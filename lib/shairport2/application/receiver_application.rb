module Shairport2
  class ReceiverApplication
    StartupError = Class.new(StandardError)

    def initialize(runtime: method(:run_receiver), stderr: $stderr, clock_factory: method(:start_clock),
                   aac_supported: method(:aac_fltp_supported?), output_factory: method(:start_output))
      @runtime = runtime
      @stderr = stderr
      @clock_factory = clock_factory
      @aac_supported = aac_supported
      @output_factory = output_factory
    end

    def run(settings)
      clock = @clock_factory.call(settings)
      unless @aac_supported.call
        raise StartupError, 'shairport-2 can not run on this system. Run "shairport-2 -h" for more information.'
      end
      output = @output_factory.call(settings)
      @runtime.call(settings, clock: clock, output: output)
    rescue StartupError => error
      @stderr.puts("fatal error: #{error.message}")
      1
    ensure
      begin
        output&.close
      ensure
        clock&.close
      end
    end

    private

    def run_receiver(settings, clock:, output:)
      require_relative "receiver_runtime"
      ReceiverRuntime.new(stderr: @stderr).call(settings, clock: clock, output: output)
    end

    def start_clock(settings)
      require_relative "../timing/receiver_clock_source"
      Timing::ReceiverClockSource.new(name: settings.network.nqptp_shared_memory_interface_name).start
    rescue Timing::ReceiverClockSource::Unavailable => error
      raise StartupError, error.message
    end

    def aac_fltp_supported?
      require_relative "../native/ffmpeg_decoder_capabilities"
      Native::FFmpegDecoderCapabilities.aac_fltp_supported?
    end

    def start_output(settings)
      require_relative "../audio/pulse_output"
      Audio::PulseOutput.new(server: settings.output.server, sink: settings.output.sink,
                             application_name: settings.output.application_name || settings.network.app_name,
                             default_channel_layouts: settings.output.default_channel_layouts)
    rescue Audio::AudioError => error
      detail = error.native_code ? Native::PulseAudio.pa_strerror(error.native_code) : error.message
      raise StartupError, "failed to connect to the pulseaudio context -- the error message is \"#{detail}\"."
    end
  end
end
