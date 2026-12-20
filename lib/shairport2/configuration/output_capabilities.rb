module Shairport2
  OutputCapabilities = Data.define(:formats, :sample_rates, :channel_counts) do
    def self.from(configuration, diagnostics)
      OutputCapabilitiesReader.new(configuration, diagnostics).read
    end
  end

  class OutputCapabilitiesReader
    FORMAT_NAMES = %w[S8 U8 S16_LE S16_BE S24_LE S24_BE S24_3LE S24_3BE S32_LE S32_BE].freeze
    SAMPLE_RATES = [5512, 8000, 11025, 16000, 22050, 32000, 44100, 48000, 64000, 88200,
                    96000, 176400, 192000, 352800, 384000].freeze
    CHANNEL_COUNTS = (1..31).to_a.freeze

    def initialize(configuration, diagnostics)
      @configuration = configuration
      @diagnostics = diagnostics
    end

    def read
      OutputCapabilities.new(formats: read_formats,
                             sample_rates: read_numbers("rate", "output_rate", SAMPLE_RATES),
                             channel_counts: read_numbers("channel", "output_channels", CHANNEL_COUNTS))
    end

    private

    def read_formats
      setting = @configuration.lookup("pulseaudio.output_format")
      selected = []
      if setting
        values = setting.type == :string ? [setting.value] : setting.value.map(&:value)
        if values.empty?
          @diagnostics.debug(1, 'in the "output_format" setting in the "pulseaudio" section of the configuration file, an error has been detected at argument 1.')
        end
        values.each_with_index do |name, index|
          @diagnostics.debug(3, "format setting #{index}: \"#{name}\".")
          case name
          when "auto"
            if values.size != 1
              @diagnostics.warning('in the "output_format" setting in the "pulseaudio" section of the configuration file, multiple formats, including "auto", are specified, but "auto" includes all formats anyway...')
            end
            selected.concat(FORMAT_NAMES)
          when "S16", "S24", "S32"
            selected.concat(FORMAT_NAMES.select { |format| format.start_with?(name) })
          else
            if FORMAT_NAMES.include?(name)
              selected << name
            else
              @diagnostics.warning("in the \"output_format\" setting in the \"pulseaudio\" section of the configuration file, an invalid format: \"#{name}\" has been detected.")
            end
          end
        end
      end
      selected = FORMAT_NAMES & selected
      debug_set("format", selected)
      selected = FORMAT_NAMES if selected.empty?
      selected.map { |name| name.downcase.to_sym }.freeze
    end

    def debug_set(name, values)
      if values.empty?
        @diagnostics.debug(3, "No \"pulseaudio\" output #{name} settings.")
      else
        @diagnostics.debug(3, "The \"pulseaudio\" output #{name} settings are: \"#{values.join(', ')}.\".")
      end
    end

    def read_numbers(kind, name, allowed)
      setting = @configuration.lookup("pulseaudio.#{name}")
      selected = []
      if setting
        prefix = "in the \"#{name}\" setting in the \"pulseaudio\" section of the configuration file,"
        if setting.type == :string
          selected = read_auto_choice(setting.value, allowed, kind, prefix)
        else
          entries = setting.type == :int ? [setting] : setting.value
          selected = read_integer_choices(entries, allowed, kind, prefix)
        end
      end
      selected = allowed & selected
      debug_set(kind, selected)
      (selected.empty? ? allowed : selected).freeze
    end

    def read_auto_choice(value, allowed, kind, prefix)
      return allowed if value == "auto"

      if kind == "rate"
        @diagnostics.warning("#{prefix.capitalize} an invalid character string -- \"#{value}\" -- has been detected. " \
                             "(Note that numbers must not be enclosed in quotes.)")
      else
        @diagnostics.warning("#{prefix} an invalid setting: \"#{value}\" has been detected.")
      end
      []
    end

    def read_integer_choices(entries, allowed, kind, prefix)
      error_index = entries.rindex { |entry| entry.type != :int }
      if entries.empty? || error_index
        argument = entries.empty? ? 0 : error_index + 1
        message = "#{prefix} an error has been detected at argument #{argument}."
        if kind == "rate"
          @diagnostics.warning(message + " (Note that numbers must not be enclosed in quotes.)")
        else
          @diagnostics.debug(1, message)
        end
        return []
      end

      description = kind == "rate" ? "rate" : "channel count"
      @diagnostics.debug(3, "#{entries.size} #{description} settings found.")
      selected = []
      entries.each_with_index do |entry, index|
        value = entry.value
        @diagnostics.debug(3, "#{description} setting #{index}: #{value}.")
        if allowed.include?(value)
          selected << value
        else
          warning_prefix = kind == "rate" ? prefix.capitalize : prefix
          @diagnostics.warning("#{warning_prefix} an invalid #{description}: #{value} has been detected.")
        end
      end
      selected
    end
  end
end
