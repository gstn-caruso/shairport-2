require "dbus"

module Shairport2
  module Discovery
    # One dedicated bus connection owns the Avahi entry group. All calls run
    # serially; a change in the daemon's unique name invalidates its objects.
    class AvahiBus
      SERVICE = "org.freedesktop.Avahi"
      SERVER = "#{SERVICE}.Server".freeze
      GROUP = "#{SERVICE}.EntryGroup".freeze

      def initialize(address)
        @bus = DBus::BusConnection.new(address)
      end

      def refresh_owner
        owner = @bus.proxy.GetNameOwner(SERVICE).first
        if owner != @owner
          @owner = owner
          @group = nil
          @service = @bus.service(owner)
          @server = interface(@service.object("/"), SERVER)
        end
        true
      rescue DBus::Error => error
        raise unless error.name == "org.freedesktop.DBus.Error.NameHasNoOwner"

        @owner = @group = @server = @service = nil
        false
      end

      def server_state
        @server.GetState.first
      end

      def group_state
        @group&.GetState&.first
      end

      def add_services(services, interface_index, port)
        @group ||= interface(@service.object(@server.EntryGroupNew.first), GROUP)
        services.each do |name, type, records|
          @group.AddService(interface_index, -1, 0, name, type, "", "", port, records.map(&:bytes))
        end
        @group.Commit
      end

      def update_services(services, interface_index)
        services.each do |name, type, records|
          @group.UpdateServiceTxt(interface_index, -1, 0, name, type, "", records.map(&:bytes))
        end
      end

      def alternative_name(name)
        @server.GetAlternativeServiceName(name).first
      end

      def reset
        @group&.Reset
      end

      def close
        begin
          @group&.Free
        ensure
          @bus.message_queue.socket.close unless @bus.message_queue.socket.closed?
          @group = @owner = nil
        end
      end

      private

      def interface(object, name)
        object.introspect
        object[name]
      end
    end
  end
end
