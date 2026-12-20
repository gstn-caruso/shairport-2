require_relative "home_kit"
require_relative "directory"

module Shairport2
  module Pairing
    class Management
      InvalidRequest = HomeKit::InvalidRequest

      def initialize(directory)
        @directory = directory
      end

      def add(bytes)
        message = HomeKit.parse(bytes)
        identifier = identifier_from(message)
        key = message[:public_key]
        raise InvalidRequest, "invalid pairing public key" unless key&.bytesize == Crypto::KEY_SIZE

        @directory.upsert(identifier, key)
        HomeKit.state(2).encode
      end

      def remove(bytes)
        @directory.remove(identifier_from(HomeKit.parse(bytes)))
        HomeKit.state(2).encode
      end

      def list(_bytes)
        message = HomeKit.state(2)
        @directory.snapshot.each_with_index do |record, index|
          message.add(:separator, "".b) unless index.zero?
          message.add(:identifier, record.identifier).add(:public_key, record.public_key).add_byte(:permissions, 1)
        end
        HomeKit.encode(message)
      end

      private

      def identifier_from(message)
        id = message[:identifier]
        raise InvalidRequest, "missing or invalid pairing identifier" unless id && id.bytesize <= HomeKit::MAX_DEVICE_ID_SIZE

        # The native management callback receives the identifier as a C string.
        id.split("\0", 2).first || "".b
      end
    end
  end
end
