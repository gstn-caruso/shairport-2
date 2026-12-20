module Shairport2
  class ConfigurationError < StandardError
    attr_reader :preceding_diagnostics

    def initialize(message = nil, preceding_diagnostics: [])
      super(message)
      @preceding_diagnostics = preceding_diagnostics.dup.freeze
    end
  end
end
