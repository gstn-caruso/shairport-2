require "ffi"

module Shairport2
  module Native
    module FFmpegDecoderCapabilities
      extend FFI::Library

      ffi_lib %w[libavcodec.so.63 libavcodec.so.62 libavcodec.so.61 libavcodec.so.60 libavcodec.so.59]

      AAC_CODEC_ID = 0x15002
      ALAC_CODEC_ID = 0x15010
      SAMPLE_FORMAT_CONFIG = 3

      attach_function :avcodec_find_decoder, [:int], :pointer
      attach_function :avcodec_version, [], :uint
      attach_function :av_get_sample_fmt, [:string], :int

      if avcodec_version >= ((61 << 16) | (13 << 8) | 100)
        attach_function :avcodec_get_supported_config, [:pointer, :pointer, :int, :uint, :pointer, :pointer], :int
      end

      def self.aac_fltp_supported?
        codec = avcodec_find_decoder(AAC_CODEC_ID)
        return false if codec.null?

        float_planar = av_get_sample_fmt("fltp")
        if respond_to?(:avcodec_get_supported_config)
          FFI::MemoryPointer.new(:pointer) do |formats|
            FFI::MemoryPointer.new(:int) do |count|
              result = avcodec_get_supported_config(nil, codec, SAMPLE_FORMAT_CONFIG, 0, formats, count)
              pointer = formats.read_pointer
              length = count.read_int
              return result >= 0 && length.positive? && !pointer.null? &&
                     pointer.read_array_of_int(length).include?(float_planar)
            end
          end
        else
          # Before FFmpeg 7.1 the sample format list is a field of AVCodec.
          require_relative "ffmpeg"
          formats = FFmpeg.shairport_codec_sample_formats(codec)
          return false if formats.null?

          index = 0
          until (format = formats.get_int(index * FFI.type_size(:int))) == -1
            return true if format == float_planar

            index += 1
          end
          false
        end
      end
    end
  end
end
