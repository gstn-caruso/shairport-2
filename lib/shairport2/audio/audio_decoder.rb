require_relative "audio_error"
require_relative "audio_format"
require_relative "decoded_audio_frame"
require_relative "../native/ffmpeg"
require_relative "../native/ffmpeg_decoder_capabilities"

module Shairport2
  module Audio
    class AudioDecoder
      NATIVE = Native::FFmpeg
      INT_MAX = (1 << 31) - 1

      def self.aac_fltp_supported?
        Native::FFmpegDecoderCapabilities.aac_fltp_supported?
      end

      def initialize
        @mutex = Mutex.new
      end

      def prepare(format)
        @mutex.synchronize do
          return :unchanged if format == @format && @context

          codec_id = format.aac? ? Native::FFmpegDecoderCapabilities::AAC_CODEC_ID :
            Native::FFmpegDecoderCapabilities::ALAC_CODEC_ID
          codec = NATIVE.avcodec_find_decoder(codec_id)

          raise AudioError.new(:codec_unavailable) if codec.null?

          replacement = NATIVE.avcodec_alloc_context3(codec)
          raise AudioError.new(:allocation_failed) if replacement.null?

          begin
            supply_alac_cookie(replacement, format) unless format.aac?
            opened = NATIVE.avcodec_open2(replacement, codec, nil)
            raise AudioError.new(:open_failed, opened) if opened.negative?

            NATIVE.shairport_codec_set_sample_rate(replacement, format.sample_rate)
            release_context(@context)
            @context = replacement
            @format = format
            replacement = nil
            :changed
          ensure
            release_context(replacement)
          end
        end
      end

      def decode(bytes)
        @mutex.synchronize do
          raise AudioError.new(:packet_too_short) if bytes.bytesize <= 8
          raise AudioError.new(:not_prepared) unless @context
          raise AudioError.new(:packet_too_large) if bytes.bytesize > INT_MAX

          packet = NATIVE.av_packet_alloc
          raise AudioError.new(:allocation_failed) if packet.null?

          begin
            data = padded_copy(bytes)
            begin
              allocated = NATIVE.av_packet_from_data(packet, data, bytes.bytesize)
              raise AudioError.new(:allocation_failed, allocated) if allocated.negative?

              data = nil # Ownership passed to the packet.
            ensure
              NATIVE.av_free(data) if data
            end
            sent = NATIVE.avcodec_send_packet(@context, packet)
            raise AudioError.new(:send_failed, sent) if sent.negative?

            receive_frame
          ensure
            NATIVE.free_pointer(packet, :av_packet_free)
          end
        end
      end

      def current_format
        @mutex.synchronize { @format }
      end

      def decoded_sample_format
        @mutex.synchronize do
          return unless @context

          sample_format = NATIVE.shairport_codec_sample_format(@context)
          NATIVE.av_get_sample_fmt_name(sample_format)&.to_sym
        end
      end

      def reset
        @mutex.synchronize do
          release_context(@context)
          @context = @format = nil
        end
      end
      alias close reset

      private

      def release_context(context)
        NATIVE.free_pointer(context, :avcodec_free_context)
      end

      def padded_copy(bytes)
        data = NATIVE.av_mallocz(bytes.bytesize + NATIVE.shairport_ffmpeg_padding_size)
        raise AudioError.new(:allocation_failed) if data.null?

        begin
          data.put_bytes(0, bytes)
          data
        rescue Exception
          NATIVE.av_free(data)
          raise
        end
      end

      def supply_alac_cookie(context, format)
        # The 12-byte atom header is followed by a network-order ALACSpecificConfig.
        cookie = [36, "alac", 0, format.frames_per_packet, 0, format.sample_bits,
                  40, 10, 14, format.channels, 255, 0, 0, format.sample_rate].pack("Na4NNCCCCCCnNNN")
        data = padded_copy(cookie)
        NATIVE.shairport_codec_set_extradata(context, data, cookie.bytesize)
      end

      def receive_frame
        frame = NATIVE.av_frame_alloc
        raise AudioError.new(:allocation_failed) if frame.null?

        begin
          received = NATIVE.avcodec_receive_frame(@context, frame)
          raise AudioError.new(:receive_failed, received) if received.negative?

          copy_frame(frame)
        ensure
          NATIVE.free_pointer(frame, :av_frame_free)
        end
      end

      def copy_frame(frame)
        samples = NATIVE.shairport_frame_samples(frame)
        channels = NATIVE.shairport_frame_channels(frame)
        format = NATIVE.shairport_frame_format(frame)
        sample_bytes = NATIVE.av_get_bytes_per_sample(format)
        if samples.negative? || channels <= 0 || sample_bytes <= 0
          raise AudioError.new(:invalid_frame)
        end

        planar = NATIVE.av_sample_fmt_is_planar(format) != 0
        plane_size = samples * sample_bytes * (planar ? 1 : channels)
        planes = Array.new(planar ? channels : 1) do |index|
          next "".b.freeze if plane_size.zero?

          pointer = NATIVE.shairport_frame_plane(frame, index)
          raise AudioError.new(:invalid_frame) if pointer.null?

          pointer.read_bytes(plane_size).freeze
        end.freeze
        DecodedAudioFrame.new(samples, NATIVE.shairport_frame_sample_rate(frame), channels,
                              NATIVE.av_get_sample_fmt_name(format).to_sym, planes)
      end
    end
  end
end
