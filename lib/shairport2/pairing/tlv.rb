# TLV helpers are adapted from ESP homekit:
#    <https://github.com/maximkulkin/esp-homekit>
#
# The MIT License (MIT)
#
# Permission is hereby granted, free of charge, to any person obtaining a copy of
# this software and associated documentation files (the "Software"), to deal in
# the Software without restriction, including without limitation the rights to
# use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
# of the Software, and to permit persons to whom the Software is furnished to do
# so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
#

module Shairport2
  module Pairing
    class Tlv
      TYPES = {
        method: 0, identifier: 1, salt: 2, public_key: 3, proof: 4, encrypted_data: 5,
        state: 6, error: 7, retry_delay: 8, certificate: 9, signature: 10, permissions: 11,
        fragment_data: 13, fragment_last: 14, flags: 19, separator: 255
      }.freeze
      Entry = Data.define(:type, :value)
      ParseError = Class.new(StandardError)
      MAX_FRAGMENT = 255

      def self.parse(bytes) = new.parse(bytes)

      def initialize
        @entries = []
      end

      def add(type, value)
        @entries << Entry.new(type_number(type), value.b.freeze)
        self
      end

      def add_byte(type, value)
        raise ArgumentError, "TLV value outside uint8" unless value.between?(0, 255)

        add(type, [value].pack("C"))
      end

      def [](type)
        number = type_number(type)
        @entries.find { |entry| entry.type == number }&.value
      end

      def byte(type)
        value = self[type]
        value.getbyte(0) if value&.bytesize == 1
      end

      def entries = @entries.dup.freeze

      def encode
        result = "".b
        @entries.each do |entry|
          if entry.value.empty?
            result << [entry.type, 0].pack("CC")
            next
          end
          offset = 0
          while offset < entry.value.bytesize
            fragment = entry.value.byteslice(offset, MAX_FRAGMENT)
            result << [entry.type, fragment.bytesize].pack("CC") << fragment
            offset += fragment.bytesize
          end
        end
        result
      end

      # Complete logical values remain appended when a later field is malformed.
      def parse(bytes)
        offset = 0
        while offset < bytes.bytesize
          raise ParseError, "truncated TLV header" if offset + 2 > bytes.bytesize

          type = bytes.getbyte(offset)
          value = "".b
          loop do
            size = bytes.getbyte(offset + 1)
            raise ParseError, "truncated TLV value" if offset + 2 + size > bytes.bytesize

            value << bytes.byteslice(offset + 2, size)
            offset += 2 + size
            break unless size == MAX_FRAGMENT && offset + 2 <= bytes.bytesize &&
                         bytes.getbyte(offset) == type && bytes.getbyte(offset + 1).positive?
          end
          @entries << Entry.new(type, value.freeze)
        end
        self
      end

      private

      def type_number(type)
        number = type.is_a?(Symbol) ? TYPES.fetch(type) : type
        raise ArgumentError, "TLV type outside uint8" unless number.is_a?(Integer) && number.between?(0, 255)

        number
      end
    end
  end
end
