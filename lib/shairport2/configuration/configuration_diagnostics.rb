require_relative "configuration_error"

module Shairport2
  ConfigurationDiagnostic = Data.define(:kind, :message)

  class ConfigurationDiagnostics
    def initialize
      @entries = []
    end

    def warning(message)
      record(:warning, message)
    end

    def notice(message)
      record(:notice, message)
    end

    def entries
      @entries.dup.freeze
    end

    def reject(message)
      raise ConfigurationError.new(message, preceding_diagnostics: entries)
    end

    private

    def record(kind, message)
      entry = ConfigurationDiagnostic.new(kind: kind, message: message.dup.freeze)
      @entries << entry
      entry
    end
  end
end
