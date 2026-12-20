require "ffi"
require_relative "../configuration/configuration_error"
require_relative "../configuration/configuration_setting"

module Shairport2
  module Native
    module LibConfig
      extend FFI::Library

      # The public config_t layout and setting header offsets match libconfig
      # 1.7.3 (Ubuntu 26.04) and 1.8.3 (Arch). Load only the verified SONAMEs.
      ffi_lib ENV["SHAIRPORT2_LIBCONFIG_LIBRARY"] || %w[libconfig.so.15 libconfig.so.11]

      class Config < FFI::Struct
        layout :root, :pointer,
               :destructor, :pointer,
               :options, :int,
               :tab_width, :ushort,
               :float_precision, :ushort,
               :default_format, :ushort,
               :include_dir, :pointer,
               :include_fn, :pointer,
               :error_text, :pointer,
               :error_file, :pointer,
               :error_line, :int,
               :error_type, :int,
               :filenames, :pointer,
               :hook, :pointer
      end

      class SettingHeader < FFI::Struct
        layout :name, :pointer, :type, :ushort
      end

      TYPES = {
        1 => :group, 2 => :int, 3 => :int64, 4 => :float,
        5 => :string, 6 => :bool, 7 => :array, 8 => :list
      }.freeze
      FILE_IO_ERROR = 1

      attach_function :config_init, [:pointer], :void
      attach_function :config_read_file, [:pointer, :string], :int
      attach_function :config_destroy, [:pointer], :void
      attach_function :config_setting_length, [:pointer], :int
      attach_function :config_setting_get_elem, [:pointer, :uint], :pointer
      attach_function :config_setting_get_string, [:pointer], :string
      attach_function :config_setting_get_int, [:pointer], :int
      attach_function :config_setting_get_int64, [:pointer], :int64
      attach_function :config_setting_get_float, [:pointer], :double
      attach_function :config_setting_get_bool, [:pointer], :int

      def self.read(path)
        config = Config.new
        config_init(config)
        begin
          if config_read_file(config, path).zero?
            raise ConfigurationError, error_message(config, path)
          end

          read_group(config[:root])
        ensure
          config_destroy(config)
        end
      end

      def self.error_message(config, path)
        detail = config[:error_text].read_string
        if config[:error_type] == FILE_IO_ERROR
          "Error reading configuration file \"#{path}\": \"#{detail}\"."
        else
          file = config[:error_file].null? ? "(null)" : config[:error_file].read_string
          "Line #{config[:error_line]} of the configuration file \"#{file}\":\n#{detail}"
        end
      end

      def self.children(pointer)
        Array.new(config_setting_length(pointer)) do |index|
          config_setting_get_elem(pointer, index)
        end
      end

      def self.read_group(pointer)
        children(pointer).to_h do |child|
          name = SettingHeader.new(child)[:name].read_string.freeze
          [name, read_setting(child)]
        end.freeze
      end

      def self.read_setting(pointer)
        type = TYPES.fetch(SettingHeader.new(pointer)[:type])
        value = case type
                when :group then read_group(pointer)
                when :int then config_setting_get_int(pointer)
                when :int64 then config_setting_get_int64(pointer)
                when :float then config_setting_get_float(pointer)
                when :string then config_setting_get_string(pointer).freeze
                when :bool then !config_setting_get_bool(pointer).zero?
                when :array, :list then children(pointer).map { |child| read_setting(child) }.freeze
                end
        ConfigurationSetting.new(type: type, value: value)
      end

      private_class_method :error_message, :children, :read_group, :read_setting
    end
  end
end
