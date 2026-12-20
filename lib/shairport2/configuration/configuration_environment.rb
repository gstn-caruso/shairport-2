module Shairport2
  ConfigurationEnvironment = Data.define(:hostname, :package_version, :detailed_version, :firmware_version,
                                         :hardware_address, :endianness, :timing_interface_name, :interface_index) do
    def initialize(hostname: "", package_version: "", detailed_version: "", firmware_version: "",
                   hardware_address: Array.new(6, 0), endianness: :little,
                   timing_interface_name: "/nqptp", interface_index: nil)
      unless hardware_address.length == 6 && hardware_address.all? { |byte| byte.is_a?(Integer) && byte.between?(0, 255) }
        raise ArgumentError, "Hardware address must contain six octets"
      end

      super(hostname: hostname.dup.freeze, package_version: package_version.dup.freeze,
            detailed_version: detailed_version.dup.freeze, firmware_version: firmware_version.dup.freeze,
            hardware_address: hardware_address.dup.freeze, endianness: endianness,
            timing_interface_name: timing_interface_name.dup.freeze, interface_index: interface_index)
    end
  end
end
