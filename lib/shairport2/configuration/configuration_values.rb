module Shairport2
  module ConfigurationValues
    def self.non_empty_string(configuration, path, diagnostics)
      value = configuration.lookup(path)&.value
      return value unless value&.empty?

      diagnostics.warning("The \"#{path}\" parameter is an empty string and has been ignored.")
      nil
    end

    def self.yes_no(value, diagnostics)
      case value.downcase
      when "yes" then true
      when "no" then false
      else diagnostics.reject(yield)
      end
    end

    def self.general_interval(configuration, name, diagnostics, default:, maximum:)
      value = configuration.lookup("general.#{name}")&.value&.to_f || default
      return value if value.between?(0.0, maximum)

      diagnostics.warning("Invalid general #{name} setting \"#{format('%f', value).downcase}\". " \
                          "It should be between 0.0 and #{format('%.1f', maximum)}, inclusive. " \
                          "The setting remains at #{format('%f', default)} seconds.")
      default
    end
  end
end
