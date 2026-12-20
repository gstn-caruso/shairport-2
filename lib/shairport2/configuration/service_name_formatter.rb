module Shairport2
  class ServiceNameFormatter
    MAX_SERVICE_NAME_BYTES = 50

    def initialize(hostname:, package_version:, detailed_version:)
      @hostname = hostname.b
      last_dot = @hostname.rindex(".")
      @hostname = @hostname.byteslice(0, last_dot) if last_dot
      @hostname.freeze
      @package_version = package_version.b.freeze
      @detailed_version = detailed_version.b.freeze
    end

    def format(pattern = "%H")
      capitalized = @hostname.sub(/\A[a-z]/) { |letter| letter.upcase }
      name = pattern.b.gsub("%h") { @hostname }
      name = name.gsub("%H") { capitalized }
      name = name.gsub("%v") { @package_version }
      name = name.gsub("%V") { @detailed_version }
      truncate(name).force_encoding(pattern.encoding)
    end

    private

    def truncate(name)
      return name if name.bytesize <= MAX_SERVICE_NAME_BYTES

      prefix_length = MAX_SERVICE_NAME_BYTES - 3
      # The name limit is measured in bytes, but the ellipsis must not split a UTF-8 character.
      while prefix_length.positive? && (name.getbyte(prefix_length) & 0xc0) == 0x80
        prefix_length -= 1
      end
      name.byteslice(0, prefix_length) + "..."
    end
  end
end
