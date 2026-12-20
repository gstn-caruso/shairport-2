# SPDX-License-Identifier: GPL-2.0-only
# NQPTP EUI-64 clock identity derivation adapted from NQPTP.
# Copyright (c) 2021-2022 Mike Brady.

require "socket"

module Shairport2
  module Timing
    module ClockIdentity
      HARDWARE_LENGTH_OFFSET = 11
      HARDWARE_ADDRESS_OFFSET = 12
      HARDWARE_ADDRESS_CAPACITY = 8

      def self.local
        interface = Socket.getifaddrs.find do |entry|
          entry.name != "lo" && entry.addr&.afamily == Socket::AF_PACKET
        end
        return 0 unless interface

        # Linux sockaddr_ll: sll_halen at byte 11 and sll_addr starts at byte 12.
        address = interface.addr.to_sockaddr
        length = [address.getbyte(HARDWARE_LENGTH_OFFSET), HARDWARE_ADDRESS_CAPACITY].min
        from_hardware_address(address.byteslice(HARDWARE_ADDRESS_OFFSET, length))
      rescue SystemCallError
        0
      end

      def self.from_hardware_address(address)
        bytes = address.bytes.first(HARDWARE_ADDRESS_CAPACITY)
        bytes.insert(3, 0xff, 0xfe) if bytes.length == 6
        bytes.pack("C*").ljust(8, "\0").unpack1("Q>")
      end
    end
  end
end
