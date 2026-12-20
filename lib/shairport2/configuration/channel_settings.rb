require_relative "configuration_values"

module Shairport2
  ChannelSettings = Data.define(:six_channel_layout_mask, :eight_channel_layout_mask, :mixdown_enabled,
                                :mixdown_layout_mask, :output_channel_mapping_enabled, :output_channel_map) do
    def self.from(configuration, diagnostics)
      require_relative "../native/ffmpeg_channel_layout"
      native = Native::FFmpegChannelLayout
      eight = read_surround(configuration, diagnostics, native, name: "eight", count: 8, default: "7.1", example: "7.1")
      six = read_surround(configuration, diagnostics, native, name: "six", count: 6, default: "5.1(side)", example: "5.1")
      mixdown_enabled, mixdown_mask = read_mixdown(configuration, diagnostics, native)
      mapping_enabled, map = read_output_mapping(configuration, diagnostics, native)
      new(six_channel_layout_mask: six, eight_channel_layout_mask: eight,
          mixdown_enabled: mixdown_enabled, mixdown_layout_mask: mixdown_mask,
          output_channel_mapping_enabled: mapping_enabled, output_channel_map: map.freeze)
    end

    def self.read_surround(configuration, diagnostics, native, name:, count:, default:, example:)
      default_mask = native.channel_layout_from_string(default).fetch(:mask)
      setting = "#{name}_channel_mode"
      value = configuration.lookup("general.#{setting}")&.value || "on"
      case value.downcase
      when "off", "no" then return 0
      when "on", "yes" then return default_mask
      end

      layout = native.channel_layout_from_string(value)
      article = count == 8 ? "an" : "a"
      if layout && layout.fetch(:channels) == count
        return layout.fetch(:mask)
      elsif layout
        diagnostics.warning("the #{setting} setting \"#{value}\" is a #{layout.fetch(:channels)}-channel layout. If a channel layout " \
                            "is given, it must be #{article} #{count}-channel layout. #{setting} is set to \"off\".")
      else
        diagnostics.warning("the #{setting} setting \"#{value}\" is not recognised -- it should be \"off\" or \"on\" or #{article} #{name}-channel FFmpeg channel layout, e.g. \"#{example}\". #{setting} is set to \"off\".")
      end
      default_mask
    end

    def self.read_mixdown(configuration, diagnostics, native)
      value = ConfigurationValues.non_empty_string(configuration, "general.mixdown", diagnostics)
      return [true, 0] unless value

      case value.downcase
      when "off", "no"
        diagnostics.debug(1, "mixdown disabled.")
        return [false, 0]
      when "auto"
        diagnostics.debug(1, "mixdown target: auto.")
        return [true, 0]
      end
      layout = native.channel_layout_from_string(value)
      if layout
        diagnostics.debug(1, "mixdown target: \"#{value}\".")
        [true, layout.fetch(:mask)]
      else
        diagnostics.warning("the mixdown setting \"#{value}\" is not recognised -- it should be \"off\" or \"auto\" or an " \
                            "FFmpeg channel layout, e.g. \"stereo\". the mixdown is set to \"auto\".")
        [true, 0]
      end
    end

    def self.read_output_mapping(configuration, diagnostics, native)
      setting = configuration.lookup("general.output_channel_mapping")
      return [true, []] unless setting

      if setting.type == :string
        case setting.value.downcase
        when "auto"
          diagnostics.debug(1, "device output channel map chosen")
        when "off", "no"
          return [false, []]
        else
          diagnostics.warning("the output_channel_mapping setting \"#{setting.value}\" is not recognised -- it should be " \
                              "\"auto\", \"off\" or a bracketed comma-separated list of short channel names, e.g. (\"FL\", \"FR\", \"LFE\");")
        end
        return [true, []]
      end

      if setting.value.length > 8
        diagnostics.reject("general.output_channel_mapping supports at most eight channels")
      end
      names = native.supported_channel_names
      mapping = setting.value.each_with_index.map do |entry, index|
        name = entry.value
        if name == "--" || names.include?(name)
          diagnostics.debug(2, "output channel #{index} is \"#{name}\".")
          name
        else
          diagnostics.warning("during channel mapping, \"#{name}\" was not recognised as a channel name -- as a result, output channel #{index} will be silent.")
          "--".freeze
        end
      end
      if mapping.empty?
        diagnostics.warning("the output_channel_mapping setting was empty. No output channel mapping will be done.")
      end
      [true, mapping]
    end

    private_class_method :read_surround, :read_mixdown, :read_output_mapping
  end
end
