require_relative "audio_format"
require_relative "decoded_audio_frame"
require_relative "converted_audio"
require_relative "../timing/rtp_arithmetic"

module Shairport2
  module Audio
    AudioPacketMetadata = Data.define(:sequence, :timestamp, :frames, :timestamp_gap, :encoding, :ready)

    class QueuedAudioPacket
      attr_reader :metadata, :format, :samples_decoded, :decoded_sample_format, :converted_audio

      def initialize(format:, sequence:, timestamp:, timestamp_gap:, frame:)
        @format = format
        @frame = frame
        @samples_decoded = frame&.frames || 0
        @decoded_sample_format = frame&.sample_format
        @metadata = AudioPacketMetadata.new(sequence, timestamp, @samples_decoded, timestamp_gap, format.ssrc, true)
        @trimmed_frames = 0
        @converted_audio = empty_audio
      end

      def sample_format_for_conversion
        @decoded_sample_format || (@format.aac? ? :fltp : @format.sample_bits == 16 ? :s16p : :s32p)
      end

      def mute
        @metadata = @metadata.with(frames: @format.frames_per_packet) if @metadata.frames.zero?
        @frame = nil
        @converted_audio = empty_audio
        @trimmed_frames = 0
      end

      def trim_before(timestamp)
        removed = Timing::RtpArithmetic.timestamp_difference(timestamp, @metadata.timestamp)
        return true if removed <= 0
        return false if removed >= @metadata.frames

        @trimmed_frames += removed
        @metadata = @metadata.with(timestamp: timestamp, frames: @metadata.frames - removed)
        true
      end

      def starts_before?(timestamp)
        Timing::RtpArithmetic.timestamp_difference(@metadata.timestamp, timestamp).negative?
      end

      def convert_with(resampler)
        return if !@frame && @metadata.frames.zero?

        apply_trim
        converted = @frame ? resampler.convert(@frame) : resampler.silence(@metadata.frames)
        @converted_audio = converted
        @metadata = @metadata.with(frames: converted.frames)
        @frame = nil
        converted
      end

      private

      def apply_trim
        return unless @frame && @trimmed_frames.positive?

        removed = [@trimmed_frames, @frame.frames].min
        planes = @frame.planes.map do |plane|
          stride = plane.bytesize / @frame.frames
          plane.byteslice(removed * stride, plane.bytesize - removed * stride).freeze
        end.freeze
        @frame = @frame.with(frames: @frame.frames - removed, planes: planes)
        @trimmed_frames = 0
      end

      def empty_audio
        ConvertedAudio.new("".b.freeze, 0, 0, NativePcmShape.new(0, 0, 0))
      end
    end
  end
end
