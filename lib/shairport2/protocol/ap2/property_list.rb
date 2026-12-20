require_relative "../../native/lib_plist"

module Shairport2
  module Protocol
    module AP2
      module PropertyList
        NativePlist = Native::LibPlist
        ParseError = Class.new(StandardError)
        SerializationError = Class.new(StandardError)
        UID = Data.define(:value)
        UINT64_MAX = (1 << 64) - 1
        INT64_MIN = -(1 << 63)
        APPLE_EPOCH = 978_307_200
        INT32_RANGE = (-(1 << 31))..((1 << 31) - 1)

        def self.load(bytes)
          raise ParseError, "property list is too large" if bytes.bytesize > (1 << 32) - 1

          output = FFI::MemoryPointer.new(:pointer)
          input = FFI::MemoryPointer.from_string(bytes)
          status = NativePlist.plist_from_memory(input, bytes.bytesize, output, nil)
          root = output.read_pointer
          raise ParseError, "invalid property list (#{status})" if status != NativePlist::SUCCESS || root.null?

          read_node(root)
        rescue SystemStackError
          raise ParseError, "property list nesting is too deep"
        ensure
          NativePlist.plist_free(root) if root && !root.null?
        end

        def self.dump(value, format: :binary)
          serializer = case format
                       when :binary then :plist_to_bin
                       when :xml then :plist_to_xml
                       else raise ArgumentError, "unsupported property list format: #{format}"
                       end
          root = write_node(value, {})
          output = FFI::MemoryPointer.new(:pointer)
          length = FFI::MemoryPointer.new(:uint32)
          status = NativePlist.public_send(serializer, root, output, length)
          bytes = output.read_pointer
          raise SerializationError, "could not serialize property list (#{status})" if status != NativePlist::SUCCESS || bytes.null?

          result = bytes.read_bytes(length.read_uint32)
          format == :xml ? result.force_encoding(Encoding::UTF_8) : result
        rescue SystemStackError
          raise SerializationError, "property list nesting is too deep"
        ensure
          NativePlist.plist_mem_free(bytes) if bytes && !bytes.null?
          NativePlist.plist_free(root) if root && !root.null?
        end

        def self.read_node(node)
          case NativePlist::NODE_TYPES[NativePlist.plist_get_node_type(node)]
          when :boolean then scalar(node, :plist_get_bool_val, :uint8, :read_uint8) != 0
          when :integer
            if NativePlist.plist_int_val_is_negative(node) != 0
              scalar(node, :plist_get_int_val, :int64, :read_int64)
            else
              scalar(node, :plist_get_uint_val, :uint64, :read_uint64)
            end
          when :real then scalar(node, :plist_get_real_val, :double, :read_double)
          when :string then read_bytes(node, :plist_get_string_ptr).force_encoding(Encoding::UTF_8)
          when :data then read_bytes(node, :plist_get_data_ptr)
          when :array
            Array.new(NativePlist.plist_array_get_size(node)) { |index| read_node(NativePlist.plist_array_get_item(node, index)) }
          when :dict then read_dictionary(node)
          when :date then read_date(node)
          when :uid then UID.new(scalar(node, :plist_get_uid_val, :uint64, :read_uint64))
          when :null then nil
          else raise ParseError, "unsupported property list node type"
          end
        end

        def self.scalar(node, getter, type, read)
          output = FFI::MemoryPointer.new(type)
          NativePlist.public_send(getter, node, output)
          output.public_send(read)
        end

        def self.read_bytes(node, getter)
          length = FFI::MemoryPointer.new(:uint64)
          bytes = NativePlist.public_send(getter, node, length)
          return "".b if length.read_uint64.zero?

          raise ParseError, "invalid property list value" if bytes.null?

          bytes.read_bytes(length.read_uint64)
        end

        def self.read_dictionary(node)
          size = NativePlist.plist_dict_get_size(node)
          return {} if size.zero?

          iterator = FFI::MemoryPointer.new(:pointer)
          NativePlist.plist_dict_new_iter(node, iterator)
          cursor = iterator.read_pointer
          raise ParseError, "could not iterate property list dictionary" if cursor.null?

          key = FFI::MemoryPointer.new(:pointer)
          value = FFI::MemoryPointer.new(:pointer)
          size.times.to_h do
            NativePlist.plist_dict_next_item(node, cursor, key, value)
            name, item = key.read_pointer, value.read_pointer
            begin
              raise ParseError, "invalid property list dictionary entry" if name.null? || item.null?

              [name.read_string.force_encoding(Encoding::UTF_8), read_node(item)]
            ensure
              NativePlist.plist_mem_free(name) unless name.null?
            end
          end
        ensure
          NativePlist.plist_mem_free(cursor) if cursor && !cursor.null?
        end

        def self.read_date(node)
          unix_seconds = scalar(node, :plist_get_unix_date_val, :int64, :read_int64)
          return Time.at(unix_seconds).utc unless INT32_RANGE.cover?(unix_seconds - APPLE_EPOCH)

          seconds = FFI::MemoryPointer.new(:int32)
          microseconds = FFI::MemoryPointer.new(:int32)
          NativePlist.plist_get_date_val(node, seconds, microseconds)
          Time.at(seconds.read_int32 + APPLE_EPOCH, microseconds.read_int32, :microsecond).utc
        end

        def self.write_node(value, ancestors)
          node = case value
                 when TrueClass then NativePlist.plist_new_bool(1)
                 when FalseClass then NativePlist.plist_new_bool(0)
                 when Integer then write_integer(value)
                 when Float then NativePlist.plist_new_real(value)
                 when String
                   if value.encoding == Encoding::BINARY
                     NativePlist.plist_new_data(FFI::MemoryPointer.from_string(value), value.bytesize)
                   else
                     NativePlist.plist_new_string(text(value))
                   end
                 when Array then write_collection(value, ancestors, NativePlist.plist_new_array) do |array|
                   value.each { |item| NativePlist.plist_array_append_item(array, write_node(item, ancestors)) }
                 end
                 when Hash then write_collection(value, ancestors, NativePlist.plist_new_dict) do |dict|
                   value.each do |key, item|
                     name = text(key)
                     NativePlist.plist_dict_set_item(dict, name, write_node(item, ancestors))
                   end
                 end
                 when Time then write_date(value)
                 when UID
                   raise SerializationError, "property list UID outside uint64" unless value.value.between?(0, UINT64_MAX)

                   NativePlist.plist_new_uid(value.value)
                 when NilClass then NativePlist.plist_new_null
                 else raise SerializationError, "unsupported property list value: #{value.class}"
                 end
          raise SerializationError, "could not allocate property list node" if node.null?

          node
        end

        def self.write_collection(value, ancestors, node)
          raise SerializationError, "could not allocate property list collection" if node.null?
          raise SerializationError, "cyclic property list" if ancestors.key?(value.object_id)

          ancestors[value.object_id] = true
          begin
            yield node
          ensure
            ancestors.delete(value.object_id)
          end
          node
        rescue Exception
          NativePlist.plist_free(node) unless node.null?
          raise
        end

        def self.write_integer(value)
          raise SerializationError, "property list integer outside int64/uint64" unless value.between?(INT64_MIN, UINT64_MAX)

          value.negative? ? NativePlist.plist_new_int(value) : NativePlist.plist_new_uint(value)
        end

        def self.write_date(value)
          return NativePlist.plist_new_unix_date(value.to_i) if value.usec.zero?

          seconds = value.to_i - APPLE_EPOCH
          unless INT32_RANGE.cover?(seconds)
            raise SerializationError, "fractional property list date outside the libplist date range"
          end

          NativePlist.plist_new_date(seconds, value.usec)
        end

        def self.text(value)
          raise SerializationError, "property list text requires a string" unless value.is_a?(String)

          encoded = value.encode(Encoding::UTF_8)
          raise SerializationError, "property list text must be valid UTF-8 without NUL" unless encoded.valid_encoding? && !encoded.include?("\0")

          encoded
        rescue EncodingError => error
          raise SerializationError, error.message
        end

        private_class_method :read_node, :scalar, :read_bytes, :read_dictionary, :read_date, :write_node,
                             :write_collection, :write_integer, :write_date, :text
      end
    end
  end
end
