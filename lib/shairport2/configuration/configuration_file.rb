require_relative "configuration_error"
require_relative "configuration_setting"

module Shairport2
  ConfigurationFile = Data.define(:path, :real_path, :settings) do
    def lookup(path)
      name, *children = path.split(".")
      setting = settings[name]
      children.each do |child|
        return nil unless setting&.type == :group

        setting = setting.value[child]
      end
      setting
    end

    def self.load(options, default_path:)
      explicit_path = options.configuration_path
      path = explicit_path || default_path
      real_path = resolve_path(path, explicit: !explicit_path.nil?)
      return new(path: path.dup.freeze, real_path: nil, settings: {}.freeze) unless real_path

      if explicit_path && !File.readable_real?(path)
        raise ConfigurationError, "Unable to read configuration #{path}: #{Errno::EACCES.new.message}"
      end

      require_relative "../native/lib_config"
      settings = Native::LibConfig.read(real_path)

      new(path: path.dup.freeze, real_path: real_path.freeze, settings: settings)
    end

    def self.resolve_path(path, explicit:)
      File.realpath(path)
    rescue SystemCallError => error
      return nil if !explicit && error.is_a?(Errno::ENOENT)

      raise ConfigurationError, "Unable to read configuration #{path}: #{error.class.new.message}"
    end

    private_class_method :resolve_path
  end
end
