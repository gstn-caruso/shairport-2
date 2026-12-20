require "timeout"
require_relative "avahi_bus"
require_relative "txt_records"

module Shairport2
  module Discovery
    class DiscoveryError < StandardError; end

    class AvahiPublisher
      SERVER_RUNNING = 2
      GROUP_UNCOMMITTED = 0
      GROUP_ESTABLISHED = 2
      GROUP_COLLISION = 3
      GROUP_FAILURE = 4

      def initialize(network:, identity:, public_key:, diagnostic: nil,
                     address: DBus::ASystemBus.system_bus_address, poll_interval: 0.2)
        @network = network
        @records = TxtRecords.new(network: network, identity: identity, public_key: public_key)
        @initial_status_flags = identity.status_flags
        @desired = [@initial_status_flags, nil, false].freeze
        @raop_name = network.ap1_prefix.pack("C*").unpack1("H*").upcase + "@" + network.service_name
        @interface_index = network.interface ? network.interface_index : -1
        @address = address
        @poll_interval = poll_interval
        @diagnostic = diagnostic
        @mutex = Mutex.new
        @lifecycle = Mutex.new
        @changed = ConditionVariable.new
        @closed = false
      end

      def start
        @lifecycle.synchronize do
          raise DiscoveryError, "Avahi publisher has already started or closed" if @worker || @closed

          begin
            @bus = Timeout.timeout(3) { AvahiBus.new(@address) }
            Timeout.timeout(3) { tick }
            @worker = Thread.new { run }
          rescue DBus::Error, SystemCallError, IOError, EOFError, Timeout::Error => error
            release_connection
            raise DiscoveryError, "Could not establish Avahi advertisement: #{error.message}"
          end
        end
        self
      end

      def update(snapshot)
        desired = [snapshot.status_flags, snapshot.group_id&.dup&.freeze, snapshot.group_contains_leader].freeze
        @mutex.synchronize do
          return if @closed || desired == @desired

          @desired = desired
          @changed.broadcast
        end
      end

      def close
        @lifecycle.synchronize do
          @mutex.synchronize do
            @closed = true
            @changed.broadcast
          end
          @worker&.join
          release_connection unless @worker
        end
      end

      private

      def run
        until @mutex.synchronize { @closed }
          begin
            Timeout.timeout(3) do
              @bus ||= AvahiBus.new(@address)
              tick
            end
          rescue DBus::Error, SystemCallError, IOError, EOFError, Timeout::Error => error
            @diagnostic&.call(:avahi_disconnected, error.message)
            release_connection
          end
          @mutex.synchronize { @changed.wait(@mutex, @poll_interval) unless @closed }
        end
      ensure
        release_connection
      end

      def tick
        unless @bus.refresh_owner
          @published = nil
          return
        end
        if @bus.server_state != SERVER_RUNNING
          @bus.reset if @published
          @published = nil
          return
        end
        desired = @mutex.synchronize { @desired }
        state = @bus.group_state
        if state == GROUP_COLLISION
          @raop_name = @bus.alternative_name(@raop_name)
          @diagnostic&.call(:avahi_collision, @raop_name)
          @bus.reset
          @published = nil
        elsif state == GROUP_FAILURE
          @diagnostic&.call(:avahi_group_failed, @raop_name)
          @bus.reset
          @published = nil
        end
        if state.nil? || state == GROUP_UNCOMMITTED || @published.nil?
          @bus.add_services(services(desired), @interface_index, @network.port)
          @published = desired
        elsif state == GROUP_ESTABLISHED && desired != @published
          # Principal-session changes update only the secondary AirPlay TXT.
          @bus.update_services([services(desired).first], @interface_index)
          @published = desired
        end
      end

      def services(snapshot)
        flags, group_id, group_contains_leader = snapshot
        [
          [@network.service_name, @network.regtype2,
           @records.airplay(status_flags: flags, group_id: group_id, group_contains_leader: group_contains_leader)],
          [@raop_name, @network.regtype, @records.raop(status_flags: @initial_status_flags)]
        ]
      end

      def release_connection
        begin
          Timeout.timeout(2) { @bus&.close }
        rescue DBus::Error, IOError, SystemCallError, EOFError, Timeout::Error
          # The bus or server may already have disconnected; the session owns no other resources.
        ensure
          @bus = nil
          @published = nil
        end
      end
    end
  end
end
