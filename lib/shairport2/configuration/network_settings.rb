require_relative "service_name_formatter"

module Shairport2
  NetworkSettings = Data.define(:port, :udp_port_base, :udp_port_range, :service_name, :password,
                                :regtype, :regtype2, :interface, :interface_index,
                                :missing_port_dacp_scan_interval_seconds, :app_name, :model, :srcvers, :osvers,
                                :firmware_version, :airplay_device_id, :ap1_prefix, :hw_addr,
                                :endianness, :nqptp_shared_memory_interface_name) do
    def self.from(configuration, environment:, diagnostics:)
      pattern = non_empty_string(configuration, "general.name", diagnostics) || "%H"
      default_port = 7000
      port = read_port(configuration, "general.port", diagnostics, default: default_port)
      port = default_port if port.zero?

      udp_port_base = read_port(configuration, "general.udp_port_base", diagnostics, default: 6001)
      udp_port_range = read_port(configuration, "general.udp_port_range", diagnostics, default: 10, minimum: 3, label: "range")
      password = non_empty_string(configuration, "general.password", diagnostics)
      interface, interface_index = read_interface(configuration, environment, diagnostics)
      regtype = non_empty_string(configuration, "general.regtype", diagnostics) || "_raop._tcp".freeze
      dacp_interval = read_dacp_interval(configuration, diagnostics)
      formatter = ServiceNameFormatter.new(hostname: environment.hostname, package_version: environment.package_version,
                                           detailed_version: environment.detailed_version)
      prefix = device_prefix(configuration, environment.hardware_address)
      new(port: port, udp_port_base: udp_port_base, udp_port_range: udp_port_range,
          service_name: formatter.format(pattern).freeze, password: password, regtype: regtype,
          regtype2: "_airplay._tcp".freeze, interface: interface, interface_index: interface_index,
          missing_port_dacp_scan_interval_seconds: dacp_interval, app_name: "shairport-2".freeze,
          model: "ShairportSync".freeze, srcvers: "366.0".freeze, osvers: "15.0".freeze,
          firmware_version: environment.firmware_version, airplay_device_id: device_id_text(prefix),
          ap1_prefix: prefix, hw_addr: environment.hardware_address, endianness: environment.endianness,
          nqptp_shared_memory_interface_name: environment.timing_interface_name)
    end

    def self.read_port(configuration, path, diagnostics, default:, minimum: 0, label: "number")
      setting = configuration.lookup(path)
      return default unless setting

      value = setting.value.truncate
      unless value.between?(minimum, 65535)
        diagnostics.reject("Invalid port #{label}  \"#{value}\". " \
                           "It should be between #{minimum} and 65535, default is #{default}")
      end
      value
    end

    def self.non_empty_string(configuration, path, diagnostics)
      value = configuration.lookup(path)&.value
      return value unless value&.empty?

      diagnostics.warning("The \"#{path}\" parameter is an empty string and has been ignored.")
      nil
    end

    def self.read_interface(configuration, environment, diagnostics)
      name = configuration.lookup("general.interface")&.value
      return [nil, 0] unless name

      index = environment.interface_index&.call(name) || 0
      if index.zero?
        diagnostics.notice("The mdns service interface \"#{name}\" was not found, so the setting has been ignored.")
        return [nil, 0]
      end

      [name, index]
    end

    def self.read_dacp_interval(configuration, diagnostics)
      default = 2.0
      setting = configuration.lookup("general.missing_port_dacp_scan_interval_seconds")
      return default unless setting

      value = setting.value.to_f
      return value if value.between?(0.0, 300.0)

      diagnostics.warning("Invalid general missing_port_dacp_scan_interval_seconds setting \"#{format('%f', value).downcase}\". " \
                          "It should be between 0.0 and 300.0, inclusive. The setting remains at #{format('%f', default)} seconds.")
      default
    end

    def self.device_id_text(prefix)
      prefix.map { |byte| format("%02x", byte) }.join(":").freeze
    end

    def self.device_prefix(configuration, hardware_address)
      hardware_id = hardware_address.reduce(0) { |id, byte| (id << 8) | byte }
      configured_id = configuration.lookup("general.airplay_device_id")&.value&.truncate || hardware_id
      offset = configuration.lookup("general.airplay_device_id_offset")&.value&.truncate || 0
      # The reference publishes only the low six bytes of the unsigned identifier.
      id = (configured_id + offset) & ((1 << 48) - 1)
      [id].pack("Q>").bytes.last(6).freeze
    end

    private_class_method :read_port, :non_empty_string, :read_interface, :read_dacp_interval,
                         :device_id_text, :device_prefix
  end
end
