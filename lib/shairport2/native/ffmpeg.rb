require "ffi"

module Shairport2
  module Native
    module FFmpeg
      extend FFI::Library

      # Linking through the accessor keeps the functions and layout-sensitive
      # fields tied to the same FFmpeg libraries.
      ffi_lib ENV.fetch("SHAIRPORT2_FFMPEG_ACCESSORS", File.expand_path("ffmpeg_accessors.so", __dir__))

      attach_function :shairport_ffmpeg_abi_matches, [], :int
      raise LoadError, "FFmpeg accessor/library major versions differ" if shairport_ffmpeg_abi_matches.zero?

      attach_function :shairport_ffmpeg_padding_size, [], :int
      attach_function :shairport_codec_set_extradata, [:pointer, :pointer, :int], :void
      attach_function :shairport_codec_set_sample_rate, [:pointer, :int], :void
      attach_function :shairport_codec_sample_format, [:pointer], :int
      attach_function :shairport_codec_sample_formats, [:pointer], :pointer
      attach_function :shairport_frame_samples, [:pointer], :int
      attach_function :shairport_frame_format, [:pointer], :int
      attach_function :shairport_frame_sample_rate, [:pointer], :int
      attach_function :shairport_frame_channels, [:pointer], :int
      attach_function :shairport_frame_plane, [:pointer, :int], :pointer

      attach_function :avcodec_find_decoder, [:int], :pointer
      attach_function :avcodec_alloc_context3, [:pointer], :pointer
      attach_function :avcodec_open2, [:pointer, :pointer, :pointer], :int
      attach_function :avcodec_free_context, [:pointer], :void
      attach_function :avcodec_send_packet, [:pointer, :pointer], :int, blocking: true
      attach_function :avcodec_receive_frame, [:pointer, :pointer], :int, blocking: true

      attach_function :av_packet_alloc, [], :pointer
      attach_function :av_packet_free, [:pointer], :void
      attach_function :av_packet_from_data, [:pointer, :pointer, :int], :int
      attach_function :av_frame_alloc, [], :pointer
      attach_function :av_frame_free, [:pointer], :void
      attach_function :av_mallocz, [:size_t], :pointer
      attach_function :av_free, [:pointer], :void
      attach_function :av_get_sample_fmt_name, [:int], :string
      attach_function :av_get_sample_fmt, [:string], :int
      attach_function :av_sample_fmt_is_planar, [:int], :int
      attach_function :av_get_bytes_per_sample, [:int], :int
      attach_function :av_log_set_level, [:int], :void
      ERROR_LOG_LEVEL = 16

      attach_function :shairport_channel_layout_size, [], :size_t
      attach_function :shairport_channel_layout_channels, [:pointer], :int
      attach_function :av_channel_layout_default, [:pointer, :int], :void
      attach_function :av_channel_layout_from_mask, [:pointer, :uint64], :int
      attach_function :av_channel_layout_uninit, [:pointer], :void
      attach_function :av_channel_layout_channel_from_index, [:pointer, :uint], :int
      attach_function :av_channel_name, [:pointer, :size_t, :int], :int

      attach_function :swr_alloc_set_opts2, [:pointer, :pointer, :int, :int, :pointer, :int, :int, :int, :pointer], :int
      attach_function :swr_init, [:pointer], :int
      attach_function :swr_free, [:pointer], :void
      attach_function :swr_get_out_samples, [:pointer, :int], :int
      attach_function :swr_convert, [:pointer, :pointer, :int, :pointer, :int], :int, blocking: true
      attach_function :swr_get_delay, [:pointer, :int64], :int64
      attach_function :swr_inject_silence, [:pointer, :int], :int

      def self.free_pointer(pointer, function)
        return if pointer.nil? || pointer.null?

        FFI::MemoryPointer.new(:pointer) do |holder|
          holder.write_pointer(pointer)
          public_send(function, holder)
        end
      end
    end
  end
end
