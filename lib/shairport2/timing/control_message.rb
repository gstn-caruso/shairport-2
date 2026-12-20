# SPDX-License-Identifier: GPL-2.0-only
# NQPTP control protocol adapted from NQPTP.
# Copyright (c) 2021-2022 Mike Brady.

require "socket"

module Shairport2
  module Timing
    class ControlMessage < Data.define(:command, :peers)
      MAX_SIZE = 4096

      def self.parse(bytes, name:)
        return if bytes.empty? || bytes.bytesize > MAX_SIZE
        return unless bytes.end_with?("\0", "\n")

        text = bytes.byteslice(0, bytes.bytesize - 1)
        return if text.include?("\0")

        prefix, command, *peers = text.split(/ /, -1)
        return unless prefix == name
        return unless %w[B E P T].include?(command)
        return unless peers.empty? || command == "T" && peers.all? { |peer| valid_peer?(peer) }

        new(command: command.freeze, peers: peers.map(&:freeze).freeze)
      end

      def self.valid_peer?(peer)
        return false if peer.empty? || peer.bytesize >= 64

        family(peer)
        true
      rescue SocketError
        false
      end

      def self.family(peer)
        Addrinfo.getaddrinfo(peer, nil, Socket::AF_UNSPEC, Socket::SOCK_DGRAM, 0, Socket::AI_NUMERICHOST).first.afamily
      end

      private_class_method :valid_peer?
    end
  end
end
