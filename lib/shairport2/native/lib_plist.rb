require "ffi"

module Shairport2
  module Native
    module LibPlist
      extend FFI::Library
      ffi_lib "libplist-2.0.so.4"

      NODE_TYPES = {
        0 => :boolean, 1 => :integer, 2 => :real, 3 => :string, 4 => :array, 5 => :dict,
        6 => :date, 7 => :data, 8 => :key, 9 => :uid, 10 => :null
      }.freeze
      SUCCESS = 0

      attach_function :plist_from_memory, [:pointer, :uint32, :pointer, :pointer], :int
      attach_function :plist_to_bin, [:pointer, :pointer, :pointer], :int
      attach_function :plist_to_xml, [:pointer, :pointer, :pointer], :int
      attach_function :plist_free, [:pointer], :void
      attach_function :plist_mem_free, [:pointer], :void
      attach_function :plist_get_node_type, [:pointer], :int
      attach_function :plist_get_bool_val, [:pointer, :pointer], :void
      attach_function :plist_int_val_is_negative, [:pointer], :int
      attach_function :plist_get_uint_val, [:pointer, :pointer], :void
      attach_function :plist_get_int_val, [:pointer, :pointer], :void
      attach_function :plist_get_real_val, [:pointer, :pointer], :void
      attach_function :plist_get_string_ptr, [:pointer, :pointer], :pointer
      attach_function :plist_get_data_ptr, [:pointer, :pointer], :pointer
      attach_function :plist_get_uid_val, [:pointer, :pointer], :void
      attach_function :plist_get_unix_date_val, [:pointer, :pointer], :void
      attach_function :plist_get_date_val, [:pointer, :pointer, :pointer], :void
      attach_function :plist_array_get_size, [:pointer], :uint32
      attach_function :plist_array_get_item, [:pointer, :uint32], :pointer
      attach_function :plist_dict_get_size, [:pointer], :uint32
      attach_function :plist_dict_new_iter, [:pointer, :pointer], :void
      attach_function :plist_dict_next_item, [:pointer, :pointer, :pointer, :pointer], :void
      attach_function :plist_new_bool, [:uint8], :pointer
      attach_function :plist_new_uint, [:uint64], :pointer
      attach_function :plist_new_int, [:int64], :pointer
      attach_function :plist_new_real, [:double], :pointer
      attach_function :plist_new_string, [:string], :pointer
      attach_function :plist_new_data, [:pointer, :uint64], :pointer
      attach_function :plist_new_uid, [:uint64], :pointer
      attach_function :plist_new_unix_date, [:int64], :pointer
      attach_function :plist_new_date, [:int32, :int32], :pointer
      attach_function :plist_new_null, [], :pointer
      attach_function :plist_new_array, [], :pointer
      attach_function :plist_array_append_item, [:pointer, :pointer], :void
      attach_function :plist_new_dict, [], :pointer
      attach_function :plist_dict_set_item, [:pointer, :string, :pointer], :void
    end
  end
end
