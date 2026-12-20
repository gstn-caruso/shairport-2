require "ffi"

module Shairport2
  module Native
    module FFmpegChannelLayout
      extend FFI::Library

      ffi_lib %w[libavutil.so.61 libavutil.so.60 libavutil.so.59 libavutil.so.58 libavutil.so.57]

      # AVChannelLayout's size and fields are explicitly public ABI, unlike
      # AVCodecContext and AVFrame. Validate them against the installed headers.
      class Layout < FFI::Struct
        layout :order, :int, :nb_channels, :int, :mask, :uint64, :opaque, :pointer
      end

      CHANNEL_NONE = -1
      CHANNEL_BOTTOM_FRONT_RIGHT = 40
      ORDER_NATIVE = 1
      ORDER_AMBISONIC = 3

      attach_function :av_channel_layout_from_string, [:pointer, :string], :int
      attach_function :av_channel_layout_uninit, [:pointer], :void
      attach_function :av_channel_name, [:pointer, :size_t, :int], :int

      def self.channel_layout_from_string(name)
        layout = Layout.new
        begin
          return nil if av_channel_layout_from_string(layout, name).negative?

          # A custom order holds a map pointer in the union, not a channel mask.
          mask = [ORDER_NATIVE, ORDER_AMBISONIC].include?(layout[:order]) ? layout[:mask] : 0
          { channels: layout[:nb_channels], mask: mask }.freeze
        ensure
          av_channel_layout_uninit(layout)
        end
      end

      def self.supported_channel_names
        @supported_channel_names ||= begin
          names = []
          FFI::MemoryPointer.new(:char, 32) do |buffer|
            (CHANNEL_NONE...CHANNEL_BOTTOM_FRONT_RIGHT).each do |index|
              names << buffer.read_string.freeze if av_channel_name(buffer, buffer.size, index).positive?
            end
          end
          names.freeze
        end
      end
    end
  end
end
