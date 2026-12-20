require "ffi"

module Shairport2
  module Native
    module PulseAudio
      extend FFI::Library

      ffi_lib "libpulse.so.0"

      VOLUME_NORM = 0x10000
      INVALID_INDEX = 0xffffffff
      CHANNELS_MAX = 32
      CONTEXT_READY = 4
      STREAM_READY = 2
      OPERATION_RUNNING = 0
      OPERATION_DONE = 1
      START_CORKED = 0x0001
      INTERPOLATE_TIMING = 0x0002
      NOT_MONOTONIC = 0x0004
      AUTO_TIMING_UPDATE = 0x0008
      ADJUST_LATENCY = 0x2000
      START_UNMUTED = 0x10000
      RELATIVE_VOLUME = 0x40000

      class SampleSpec < FFI::Struct
        layout :format, :int, :rate, :uint32, :channels, :uint8
      end

      class ChannelMap < FFI::Struct
        layout :channels, :uint8, :map, [:int, CHANNELS_MAX]
      end

      class Volume < FFI::Struct
        layout :channels, :uint8, :values, [:uint32, CHANNELS_MAX]
      end

      class BufferAttributes < FFI::Struct
        layout :maxlength, :uint32, :tlength, :uint32, :prebuf, :uint32,
               :minreq, :uint32, :fragsize, :uint32
      end

      # The prefixes of the introspection structures are enough for sink selection and volume.
      class SinkInfo < FFI::Struct
        layout :name, :pointer, :index, :uint32, :description, :pointer,
               :sample_spec, SampleSpec, :channel_map, ChannelMap, :owner_module, :uint32,
               :volume, Volume, :mute, :int
      end

      class ServerInfo < FFI::Struct
        layout :user_name, :pointer, :host_name, :pointer, :server_version, :pointer,
               :server_name, :pointer, :sample_spec, SampleSpec, :default_sink_name, :pointer
      end

      callback :success_cb, [:pointer, :int, :pointer], :void
      callback :sink_info_cb, [:pointer, :pointer, :int, :pointer], :void
      callback :server_info_cb, [:pointer, :pointer, :pointer], :void
      callback :subscribe_cb, [:pointer, :uint32, :uint32, :pointer], :void

      attach_function :pa_mainloop_new, [], :pointer
      attach_function :pa_mainloop_free, [:pointer], :void
      attach_function :pa_mainloop_get_api, [:pointer], :pointer
      attach_function :pa_mainloop_iterate, [:pointer, :int, :pointer], :int
      attach_function :pa_context_new, [:pointer, :string], :pointer
      attach_function :pa_context_connect, [:pointer, :string, :uint32, :pointer], :int
      attach_function :pa_context_get_state, [:pointer], :int
      attach_function :pa_context_errno, [:pointer], :int
      attach_function :pa_strerror, [:int], :string
      attach_function :pa_context_disconnect, [:pointer], :void
      attach_function :pa_context_unref, [:pointer], :void
      attach_function :pa_context_get_sink_info_by_name, [:pointer, :string, :sink_info_cb, :pointer], :pointer
      attach_function :pa_context_get_sink_info_by_index, [:pointer, :uint32, :sink_info_cb, :pointer], :pointer
      attach_function :pa_context_get_server_info, [:pointer, :server_info_cb, :pointer], :pointer
      attach_function :pa_context_set_sink_volume_by_index, [:pointer, :uint32, :pointer, :success_cb, :pointer], :pointer
      attach_function :pa_context_set_sink_mute_by_index, [:pointer, :uint32, :int, :success_cb, :pointer], :pointer
      attach_function :pa_context_set_subscribe_callback, [:pointer, :subscribe_cb, :pointer], :void
      attach_function :pa_context_subscribe, [:pointer, :uint32, :success_cb, :pointer], :pointer

      attach_function :pa_operation_get_state, [:pointer], :int
      attach_function :pa_operation_cancel, [:pointer], :void
      attach_function :pa_operation_unref, [:pointer], :void
      attach_function :pa_parse_sample_format, [:string], :int
      attach_function :pa_sample_spec_valid, [:pointer], :int
      attach_function :pa_channel_map_init_auto, [:pointer, :uint, :int], :pointer
      attach_function :pa_channel_map_init_extend, [:pointer, :uint, :int], :pointer
      attach_function :pa_channel_position_to_string, [:int], :string
      attach_function :pa_channel_map_parse, [:pointer, :string], :pointer
      attach_function :pa_cvolume_set, [:pointer, :uint, :uint32], :pointer
      attach_function :pa_cvolume_scale, [:pointer, :uint32], :pointer
      attach_function :pa_cvolume_max, [:pointer], :uint32
      attach_function :pa_cvolume_valid, [:pointer], :int

      attach_function :pa_stream_new, [:pointer, :string, :pointer, :pointer], :pointer
      attach_function :pa_stream_connect_playback, [:pointer, :string, :pointer, :uint32, :pointer, :pointer], :int
      attach_function :pa_stream_get_state, [:pointer], :int
      attach_function :pa_stream_get_device_index, [:pointer], :uint32
      attach_function :pa_stream_writable_size, [:pointer], :size_t
      # Playback writes use a null free callback, so libpulse copies the input
      # buffer before returning. FFI can pass the Ruby string directly.
      attach_function :pa_stream_write, [:pointer, :buffer_in, :size_t, :pointer, :int64, :int], :int
      attach_function :pa_stream_get_latency, [:pointer, :pointer, :pointer], :int
      attach_function :pa_stream_is_corked, [:pointer], :int
      attach_function :pa_stream_cork, [:pointer, :int, :success_cb, :pointer], :pointer
      attach_function :pa_stream_flush, [:pointer, :success_cb, :pointer], :pointer
      attach_function :pa_stream_drain, [:pointer, :success_cb, :pointer], :pointer
      attach_function :pa_stream_disconnect, [:pointer], :int
      attach_function :pa_stream_unref, [:pointer], :void
    end
  end
end
