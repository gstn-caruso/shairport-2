# SPDX-License-Identifier: GPL-2.0-only
# PTP wire layout adapted from NQPTP.
# Copyright (c) 2021-2022 Mike Brady.

require_relative "control_message"

module Shairport2
  module Timing
    class PtpPacket
      HEADER_SIZE = 34
      ANNOUNCE_SIZE = 64
      FOLLOW_UP_SIZE = 44
      SYNC_SIZE = 44
      UINT64_MASK = (1 << 64) - 1
      MIN_LENGTHS = { 0 => SYNC_SIZE, 8 => FOLLOW_UP_SIZE, 11 => ANNOUNCE_SIZE }.freeze

      def self.parse(bytes)
        return if bytes.bytesize < HEADER_SIZE || bytes.bytesize > ControlMessage::MAX_SIZE

        type = bytes.getbyte(0) & 0xf
        return unless (bytes.getbyte(1) & 0xf) == 2 && bytes.unpack1("n", offset: 2) == bytes.bytesize
        return unless MIN_LENGTHS.key?(type) && bytes.bytesize >= MIN_LENGTHS.fetch(type)

        new(bytes, type)
      end

      def self.awakening_announcement(clock_id, priority1, priority2)
        bytes = "\0".b * ANNOUNCE_SIZE
        bytes[0, 4] = [0x1b, 2, ANNOUNCE_SIZE].pack("CCn")
        bytes[6, 2] = [0x0408].pack("n")
        bytes[20, 10] = [clock_id, 32776].pack("Q>n")
        bytes[32, 2] = [5, 0xfe].pack("CC")
        bytes[44, 2] = [37].pack("n")
        bytes[47, 17] = [priority1, 0xf8fe436a, priority2, clock_id, 0, 160].pack("CNCQ>nC")
        bytes
      end

      attr_reader :type

      def initialize(bytes, type)
        @bytes = bytes.dup.freeze
        @type = type
      end
      private_class_method :new

      def clock_id = @bytes.unpack1("Q>", offset: 20)
      def priority1 = @bytes.getbyte(47)
      def priority2 = @bytes.getbyte(52)
      def grandmaster_id = @bytes.unpack1("Q>", offset: 53)

      def precise_origin
        high, low, nanos = @bytes.unpack("nNN", offset: HEADER_SIZE)
        (((high << 32) + low) * 1_000_000_000 + nanos) & UINT64_MASK
      end

      def correction
        scaled = @bytes.unpack1("q>", offset: 8)
        scaled.negative? ? -(scaled.abs / 65536) : scaled / 65536
      end
    end
  end
end
