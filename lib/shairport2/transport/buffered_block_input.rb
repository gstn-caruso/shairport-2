require_relative "buffered_audio_block"

module Shairport2
  module Transport
    BufferedBlockRead = Data.define(:status, :count, :declared_length, :prefix_remaining,
                                    :body_remaining, :error_code, :bytes)

    module BufferedBlockInput
      def self.read(input)
        prefix = input.read_exact(2)
        declared = prefix.bytes.ljust(2, "\0").unpack1("n")
        status = terminal_status(prefix.status)
        unless prefix.status == :complete
          status = :invalid_size if prefix.status == :end_of_stream && prefix.count.positive?
          return BufferedBlockRead.new(status, 0, declared, prefix.remaining, nil, prefix.error_code, "".b.freeze)
        end
        body_length = declared - 2
        unless prefix.count == 2 && (BufferedAudioBlock::MINIMUM_SIZE..BufferedAudioBlock::MAXIMUM_SIZE).cover?(body_length)
          return BufferedBlockRead.new(:invalid_size, 0, declared, prefix.remaining, nil, 0, "".b.freeze)
        end
        body = input.read_exact(body_length)
        BufferedBlockRead.new(terminal_status(body.status), body.count, declared, prefix.remaining,
                              body.remaining, body.error_code, body.bytes)
      end

      def self.terminal_status(status)
        case status
        when :end_of_stream then :channel_closed
        when :error then :read_error
        else status
        end
      end
      private_class_method :terminal_status
    end
  end
end
