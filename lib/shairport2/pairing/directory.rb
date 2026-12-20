module Shairport2
  module Pairing
    class Directory
      Record = Data.define(:identifier, :public_key)

      def initialize
        @records = []
        @mutex = Mutex.new
      end

      def upsert(identifier, public_key)
        raise ArgumentError, "pairing public key requires 32 bytes" unless public_key.bytesize == 32

        record = Record.new(identifier.b.freeze, public_key.b.freeze)
        @mutex.synchronize do
          index = @records.index { |item| item.identifier == record.identifier }
          if index
            @records[index] = record
          else
            @records.unshift(record)
          end
        end
        record
      end

      def remove(identifier)
        identifier = identifier.b
        @mutex.synchronize do
          index = @records.index { |item| item.identifier == identifier }
          !!(index && @records.delete_at(index))
        end
      end

      def lookup(identifier)
        identifier = identifier.b
        @mutex.synchronize { @records.find { |item| item.identifier == identifier }&.public_key }
      end

      def snapshot
        @mutex.synchronize { @records.dup.freeze }
      end
    end
  end
end
