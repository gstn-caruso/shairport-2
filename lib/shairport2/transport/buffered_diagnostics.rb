require_relative "../audio/audio_format"
require_relative "../timing/rtp_arithmetic"

module Shairport2
  module Transport
    # Keep incoming wire history separate from the authenticated playback plan.
    # A stream can change format or break sequence/timestamp continuity before
    # the packet has been admitted to the player.
    class BufferedDiagnostics
      def initialize(connection_id:, desired_buffer_seconds:, diagnostic:)
        @connection_id = connection_id
        @desired_buffer_seconds = desired_buffer_seconds
        @diagnostic = diagnostic
        @previous_sequence = @previous_timestamp = @previous_ssrc = 0
      end

      def packet(block, format, initial:, length:)
        if block.ssrc != @previous_ssrc && !block.ssrc.zero?
          if format
            switching = @previous_ssrc.zero? ? "" : " switching to"
            debug(2, "Connection #{@connection_id}: incoming audio encoding is#{switching} \"#{format.name}\".")
          else
            debug(2, "Unrecognised SSRC: #{block.ssrc}.")
          end
        end
        if format
          if initial
            debug(2, "Preparing initial decoding chain for #{format.name}.")
          else
            expected_sequence = (@previous_sequence + 1) & 0x7fffff
            previous_format = Audio::AudioFormat.from_ssrc(@previous_ssrc)
            expected_timestamp = Timing::RtpArithmetic.wrap_timestamp(@previous_timestamp + (previous_format&.frames_per_packet || 0))
            if block.sequence != expected_sequence
              debug(2, "reading block #{block.sequence}, the sequence number differs from the expected sequence number #{expected_sequence}. " \
                    "The previous sequence number was #{@previous_sequence}")
            end
            if block.timestamp != expected_timestamp
              debug(2, "reading block #{block.sequence}, the timestamp #{block.timestamp} differs from expected_timestamp #{expected_timestamp}.")
            end
          end
        end
        @previous_sequence = block.sequence
        @previous_timestamp = block.timestamp
        @previous_ssrc = block.ssrc unless block.ssrc.zero?
        @length = length
      end

      def play(transition)
        debug(2, "Play started.") if transition.started
        debug(2, "Play stopped.") if transition.stopped
      end

      def read_result(read)
        case read.status
        when :invalid_size
          debug(1, "Connection #{@connection_id}: invalid buffered audio block length #{read.declared_length}.")
        when :read_error
          error = SystemCallError.new(read.error_code).message
          debug(1, "error in rtp_buffered_audio_processor #{read.error_code}: \"#{error}\". Could not recv a data_len .")
        when :complete then nil
        else debug(2, "Connection #{@connection_id}: buffered audio port closed!")
        end
      end

      def admission(block, decision)
        if decision.warn_early
          debug(1, format("incoming frame, sequence number %u suddenly has a lead time of %f seconds, " \
                          "with a desired decoded buffer length of %f.", block.sequence, decision.lead_ns * 1e-9, @desired_buffer_seconds))
        end
        case decision.kind
        when :drop_before_previous
          debug(1, "dropping buffer that should have played before the last actually played.")
        when :consume_late
          debug(3, format("skipped deciphering block %u with timestamp %u because its lead time is out of range at %f seconds.",
                          block.sequence, block.timestamp, decision.lead_ns * 1e-9))
        end
      end

      def preparation_error(block, error)
        case error.kind
        when :missing_key then debug(2, "No session key, so the audio packet can not be deciphered -- skipped.")
        when :authentication_failed then debug(1, "Error decrypting audio packet #{block.sequence} -- packet length #{@length}.")
        end
      end

      def unsupported_rate(rate)
        debug(1, "Unsupported AAC sample rate #{rate}.")
      end

      def submission(block, format, plan, rate)
        if plan.first
          debug(2, "Connection #{@connection_id}: muting first AAC block -- block #{block.sequence} -- timestamp #{block.timestamp}.") if plan.mute
          debug(2, "Connection #{@connection_id}: first block #{block.sequence}, first timestamp #{block.timestamp}.")
        elsif !plan.gap.zero?
          debug(2, format("Connection %d: unexpected timestamp in block %u. Actual: %u, expected: %u difference: %d, %f ms. " \
                          "Positive means later, i.e. a gap. First timestamp was %u, payload type: \"%s\".",
                          @connection_id, block.sequence, block.timestamp, plan.expected_timestamp, plan.gap,
                          1000.0 * plan.gap / rate, plan.first_timestamp, format.name))
          if plan.mute
            debug(2, "Connection #{@connection_id}: muting first AAC block -- block #{block.sequence} -- following a timestamp discontinuity, timestamp #{block.timestamp}.")
          end
        end
        if plan.skip_too_old
          debug(2, "skipping block #{block.sequence} because it is too old. Timestamp difference: #{plan.gap}, length of block: #{format.frames_per_packet}.")
        end
      end

      private

      def debug(level, message)
        @diagnostic&.call(:buffered_debug, [level, message])
      end
    end
  end
end
