require_relative "audio_error"

module Shairport2
  module Audio
    class ChannelMapping
      def initialize(source_names, output_channels, enabled: false, names: [], device_names: "")
        @source_channels = source_names.length
        @selections = Array.new(output_channels)
        @incomplete = false
        used = Array.new(@source_channels, false)
        requested = enabled ? (names.empty? ? device_names.split : names) : []
        requested.first(output_channels).each_with_index do |name, index|
          if name == "--"
            @selections[index] = :silence
          elsif name == "FM" && @source_channels >= 2
            @selections[index] = :front_mono
          elsif (source = source_names.index(name))
            @selections[index] = source
            used[source] = true
          else
            @incomplete = true
          end
        end
        @selections.map! do |selection|
          next selection unless selection.nil?

          source = used.index(false)
          if source
            used[source] = true
            source
          else
            :silence
          end
        end
        @selections.freeze
      end

      def incomplete?
        @incomplete
      end

      def map(samples)
        unless @source_channels.positive? && !@selections.empty? &&
               (samples.length % @source_channels).zero?
          raise AudioError.new(:invalid_frame)
        end

        samples.each_slice(@source_channels).flat_map do |frame|
          @selections.map do |selection|
            case selection
            when :silence then 0
            when :front_mono then half(frame[0]) + half(frame[1])
            else frame[selection]
            end
          end
        end
      end

      def map_bytes(bytes, sample_bits)
        return bytes if @selections == (0...@source_channels).to_a

        format = sample_bits == 16 ? "s*" : "l*"
        map(bytes.unpack(format)).pack(format)
      end

      private

      def half(sample)
        # C signed integer division rounds toward zero.
        sample.negative? ? -(-sample / 2) : sample / 2
      end
    end
  end
end
