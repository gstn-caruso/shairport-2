require_relative "startup_options"
require_relative "program_version"
require_relative "../configuration/configuration_loader"

module Shairport2
  class ReceiverCommand
    def initialize(version:, default_path: version.default_configuration_path, environment:, application:, stdout: $stdout, stderr: $stderr)
      @version = version
      @default_path = default_path
      @environment = environment
      @application = application
      @stdout = stdout
      @stderr = stderr
    end

    def run(arguments)
      options = parse_options(arguments)
      return 2 unless options

      if options.operation == :version
        @stdout.puts(@version.detailed_version)
        return 0
      end

      settings = ConfigurationLoader.load(options, default_path: @default_path, environment: @environment.call(options))
      print_diagnostics(settings.diagnostics_log)
      return 0 if options.operation == :check_configuration

      @application.call(settings)
    rescue ConfigurationError => error
      print_diagnostics(error.preceding_diagnostics)
      @stderr.puts(error.message)
      1
    end

    private

    def parse_options(arguments)
      StartupOptions.parse(arguments)
    rescue ArgumentError => error
      @stderr.puts(error.message)
      nil
    end

    def print_diagnostics(entries)
      entries.each { |entry| @stderr.puts(entry.message) }
    end
  end
end
