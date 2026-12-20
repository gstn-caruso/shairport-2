require_relative "service_name_formatter"
require_relative "configuration_values"

module Shairport2
  NetworkSettings = Data.define(:port, :udp_port_base, :udp_port_range, :service_name, :password,
                                :regtype, :regtype2, :interface, :interface_index,
                                :missing_port_dacp_scan_interval_seconds, :app_name, :model, :srcvers, :osvers,
                                :firmware_version, :airplay_device_id, :ap1_prefix, :hw_addr,
                                :endianness, :nqptp_shared_memory_interface_name) do
    def self.from(configuration, environment:, diagnostics:)
      reader = NetworkSettingsReader.new(configuration, environment: environment, diagnostics: diagnostics)
      reader.read_connection
      reader.read_discovery
      reader.read_dacp_interval
      reader.finish
    end
  end

  class NetworkSettingsReader
    def initialize(configuration, environment:, diagnostics:)
      @configuration = configuration
      @environment = environment
      @diagnostics = diagnostics
    end

    def read_connection
      @pattern = ConfigurationValues.non_empty_string(@configuration, "general.name", @diagnostics) || "%H"
      default_port = 7000
      port = read_port("general.port", default: default_port)
      @port = port.zero? ? default_port : port

      @udp_port_base = read_port("general.udp_port_base", default: 6001)
      @udp_port_range = read_port("general.udp_port_range", default: 10, minimum: 3, label: "range")
      @password = ConfigurationValues.non_empty_string(@configuration, "general.password", @diagnostics)
    end

    def read_discovery
      @interface, @interface_index = read_interface
      @regtype = ConfigurationValues.non_empty_string(@configuration, "general.regtype", @diagnostics) || "_raop._tcp".freeze
    end

    def read_dacp_interval
      @dacp_interval = ConfigurationValues.general_interval(@configuration, "missing_port_dacp_scan_interval_seconds",
                                                            @diagnostics, default: 2.0, maximum: 300.0)
    end

    def finish
      formatter = ServiceNameFormatter.new(hostname: @environment.hostname, package_version: @environment.package_version,
                                           detailed_version: @environment.detailed_version)
      prefix = device_prefix(@environment.hardware_address)
      NetworkSettings.new(port: @port, udp_port_base: @udp_port_base, udp_port_range: @udp_port_range,
                          service_name: formatter.format(@pattern).freeze, password: @password, regtype: @regtype,
                          regtype2: "_airplay._tcp".freeze, interface: @interface, interface_index: @interface_index,
                          missing_port_dacp_scan_interval_seconds: @dacp_interval, app_name: "shairport-2".freeze,
                          model: "ShairportSync".freeze, srcvers: "366.0".freeze, osvers: "15.0".freeze,
                          firmware_version: @environment.firmware_version, airplay_device_id: device_id_text(prefix),
                          ap1_prefix: prefix, hw_addr: @environment.hardware_address, endianness: @environment.endianness,
                          nqptp_shared_memory_interface_name: @environment.timing_interface_name)
    end

    private

    def read_port(path, default:, minimum: 0, label: "number")
      setting = @configuration.lookup(path)
      return default unless setting

      value = setting.value.truncate
      unless value.between?(minimum, 65535)
        @diagnostics.reject("Invalid port #{label}  \"#{value}\". " \
                           "It should be between #{minimum} and 65535, default is #{default}")
      end
      value
    end

    def read_interface
      name = @configuration.lookup("general.interface")&.value
      return [nil, 0] unless name

      index = @environment.interface_index&.call(name) || 0
      if index.zero?
        @diagnostics.notice("The mdns service interface \"#{name}\" was not found, so the setting has been ignored.")
        return [nil, 0]
      end

      [name, index]
    end

    def device_id_text(prefix)
      prefix.map { |byte| format("%02x", byte) }.join(":").freeze
    end

    def device_prefix(hardware_address)
      hardware_id = hardware_address.reduce(0) { |id, byte| (id << 8) | byte }
      configured_id = @configuration.lookup("general.airplay_device_id")&.value&.truncate || hardware_id
      offset = @configuration.lookup("general.airplay_device_id_offset")&.value&.truncate || 0
      # The reference publishes only the low six bytes of the unsigned identifier.
      id = (configured_id + offset) & ((1 << 48) - 1)
      [id].pack("Q>").bytes.last(6).freeze
    end

  end
end
