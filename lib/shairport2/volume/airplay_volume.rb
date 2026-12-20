require "ffi"

module Shairport2
  module Volume
    # Match the reference's permissive C conversion before rounding to float32.
    module WireParameter
      extend FFI::Library
      ffi_lib FFI::Library::LIBC
      attach_function :atof, [:string], :double
      attach_function :strtof, [:pointer, :pointer], :float
    end
    private_constant :WireParameter

    AirPlayVolume = Data.define(:value) do
      def self.from_wire_parameter(text)
        c_string = text.byteslice(0, text.index("\0") || text.bytesize)
        new([WireParameter.atof(c_string)].pack("f").unpack1("f"))
      end

      def self.from_strict_wire_parameter(text)
        FFI::MemoryPointer.new(:char, text.bytesize + 1) do |start|
          start.write_string(text)
          FFI::MemoryPointer.new(:pointer) do |end_pointer|
            value = WireParameter.strtof(start, end_pointer)
            finish = end_pointer.read_pointer
            return nil if finish.address == start.address || !finish.read_string.match?(/\A[ \t\r\n\v\f]*\z/)

            level = new(value)
            return level if level.playable? || level.mute?

            return nil
          end
        end
      end

      def self.from_unit_level(fraction)
        new(30.0 * fraction - 30.0)
      end

      def mute?
        value == -144
      end

      def playable?
        value.finite? && (-30..0).cover?(value)
      end

      def unit_level
        playable? ? (value + 30.0) / 30.0 : 0.0
      end
    end
  end
end
