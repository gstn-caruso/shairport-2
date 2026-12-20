require "socket"
require_relative "principal_session"
require_relative "../pairing/pairing_session"
require_relative "../pairing/management"
require_relative "../pairing/fair_play_setup"
require_relative "../volume/volume_controller"

module Shairport2
  module Session
    class ReceiverSession
      attr_reader :peer_address, :peer_port, :group_id, :group_contains_leader, :dacp_id, :active_remote, :socket
      attr_accessor :client_name

      def initialize(socket:, settings:, principal:, clock:, output:, shared_volume:, shared_timing:, directory:,
                     hooks:, activity:, information:, media_factory: method(:create_media),
                     event_factory:, connection_id: 0, addresses: method(:interface_addresses), diagnostic: ->(_kind, _detail) {})
        @socket = socket
        @connection_id = connection_id
        @peer_address = socket.remote_address.ip_address.split("%", 2).first
        @peer_port = socket.remote_address.ip_port
        @local_address = socket.local_address.ip_address
        @local_ip = @local_address.split("%", 2).first
        @settings = settings
        @principal = principal
        @clock = clock
        @output = output
        @shared_volume = shared_volume
        @shared_timing = shared_timing
        @hooks = hooks.for_session(cancelled: method(:stopped?))
        @activity = activity
        @information = information
        @media_factory = media_factory
        @event_factory = event_factory
        @addresses = addresses
        @diagnostic = diagnostic
        @pairing = Pairing::PairingSession.new(device_id: settings.network.airplay_device_id, password: settings.network.password)
        @management = Pairing::Management.new(directory)
        @volume = Volume::VolumeControl.new
        @master = output if settings.output.sync_master_volume && !settings.volume.ignore_volume_control
        @volume_controller = Volume::VolumeController.new(settings: settings.volume, control: @volume, shared: @shared_volume,
                                                          master: @master,
                                                          warning: ->(message) { @diagnostic.call(:warning, message) },
                                                          output_level: ->(level) { @diagnostic.call(:output_level, level) })
        @clock_id = 0
        @group_contains_leader = false
      end

      def principal?
        @principal.current?(self)
      end

      def stopped?
        @socket.closed? || @close_after_response
      end

      def close_after_response
        @close_after_response = true
      end

      # Called during principal replacement, before the successor owns output.
      def request_retirement
        close_socket
      end

      def retire
        request_retirement
        stop_media
      end

      def close
        close_socket
        @principal.release(self)
      ensure
        @event&.close
        @data_listener&.close unless @data_listener&.closed?
        @pairing.release
      end

      def remember_remote(request)
        @dacp_id = request.header("DACP-ID")
        @active_remote = request.header("Active-Remote")
      end

      def pair_setup(body) = @pairing.setup(body)
      def pair_verify(body) = @pairing.verify(body)
      def control_cipher = @pairing.control_cipher
      def fairplay_setup(body) = Pairing::FairPlaySetup.respond(body)

      def pair_management(operation, body)
        @management.public_send(operation, body)
      rescue Pairing::Management::InvalidRequest
        nil
      end

      def suggested_volume
        if @master
          master = @master.sink_volume
          return master.muted ? Volume::AirPlayVolume.new(-144) : Volume::AirPlayVolume.from_unit_level(master.unit_level)
        end
        @volume.suggested_level(@shared_volume)
      rescue Audio::AudioError
        @volume.suggested_level(@shared_volume)
      end

      def accept_wire_volume(text)
        level = @master ? Volume::AirPlayVolume.from_strict_wire_parameter(text) : Volume::AirPlayVolume.from_wire_parameter(text)
        return unless level

        @volume.remember_level(level) unless @master
        if principal?
          @hooks.volume_changed(level.value)
          return if stopped?

          applied = @principal.with_current(self) do
            @volume_controller.apply(level, notify_hook: false)
            true
          end
        end
        @volume.remember_level(level) if @master && !applied
      end

      def setup(plist, request)
        @client_name = plist["name"] if text?(plist["name"])
        if plist.key?("streams")
          streams = plist["streams"]
          stream = streams.first if streams.is_a?(Array)
          stream = {} unless stream.is_a?(Hash)
          case @category
          when :ptp then @principal.with_current(self) { setup_media(stream, request) } || [451, nil]
          when :remote then setup_remote(stream)
          else [501, nil]
          end
        else
          setup_initial(plist)
        end
      end

      def stop_playback
        @principal.with_current(self) { stop_media }
      end

      # Invoked only with exclusive principal ownership by the registry.
      def stop_media
        @volume.perform_effects {} # Wait for any in-progress master-volume feedback.
        media, @media = @media, nil
        @unused_control&.close
        @unused_control = nil
        return unless media

        begin
          media.stop
          @clock.send_control("E")
        ensure
          @hooks.after_play
          @activity.signify(false, hooks: @hooks)
        end
      end

      def flush(timestamp)
        @principal.with_current(self) { @media&.flush(timestamp: timestamp) }
      end

      def flush_buffered(**options)
        @principal.with_current(self) { @media&.flush_buffered(**options) }
      end

      def update_anchor(clock_id:, timestamp:, time_ns:)
        @clock_id = clock_id if clock_id
        @principal.with_current(self) do
          @anchor = { clock_id: @clock_id, timestamp: timestamp, time_ns: time_ns }
          @media&.set_anchor(**@anchor)
        end
      end

      def change_rate(rate)
        @principal.with_current(self) do
          enabled = rate.odd?
          @clock.send_control(enabled ? "B" : "P")
          @anchor = nil unless enabled
          @activity.signify(enabled, hooks: @hooks)
          @media.playback_enabled = enabled if @media
        end
      end

      def feedback
        media = @media
        type = @type
        return unless media&.playing?

        {"streams" => [{"type" => type, "sr" => media.input_sample_rate.to_f}]}
      end

      private

      def create_media(**options)
        require_relative "../transport/media_session"
        Transport::MediaSession.new(**options)
      end

      def setup_initial(plist)
        case plist["timingProtocol"]
        when "PTP"
          @category = :ptp
          @group_id = plist["groupUUID"] if text?(plist["groupUUID"])
          @group_contains_leader = plist["groupContainsGroupLeader"] == true if plist.key?("groupContainsGroupLeader")
          return [453, nil] unless @principal.select(self)
          @clock.open
          return [501, nil] unless plist.key?("timingPeerInfo")

          [200, {"timingPeerInfo" => {"Addresses" => [@local_ip, *@addresses.call], "ID" => @local_ip},
                 "eventPort" => open_event, "timingPort" => 0}]
        when "NTP" then [400, nil]
        when "None"
          return [501, nil] unless plist["isRemoteControlOnly"] == true

          @category = :remote
          [200, {"eventPort" => open_event}]
        else
          @category = nil
          [501, nil]
        end
      end

      def setup_media(stream, request)
        stop_media
        @clock.send_control("T #{@peer_address}")
        @clock.send_control("B")
        remember_remote(request)
        @type = uint(stream["type"]) || 0
        unless [96, 103].include?(@type)
          @unused_control = UDPSocket.new(@socket.local_address.afamily)
          @unused_control.bind(@local_address, 0)
          return [200, {"streams" => [{"controlPort" => @unused_control.local_address.ip_port}]}]
        end

        key = stream["shk"]
        unless key.is_a?(String) && key.encoding == Encoding::BINARY && key.bytesize == 32
          @diagnostic.call(:warning, "SETUP session key must contain 32 bytes.")
          key = nil
        end
        @media = @media_factory.call(settings: @settings, output: @output, volume: @volume, clock_source: @clock,
                                     local_address: @local_address, stream_type: @type, key: key,
                                     sample_rate: @type == 96 ? uint(stream["sr"]) : nil,
                                     frames_per_packet: uint(stream["spf"]), shared_timing: @shared_timing, diagnostic: @diagnostic,
                                     connection_id: @connection_id, client_name: @client_name)
        @activity.signify(true, hooks: @hooks)
        @activity.signify(false, hooks: @hooks) if @type == 103
        return [451, nil] if stopped?

        @hooks.before_play
        return [451, nil] if stopped?

        @media.start
        level = @master ? @volume.remembered_level || suggested_volume : suggested_volume
        @hooks.volume_changed(level.value)
        return [451, nil] if stopped?

        @volume_controller.apply(level, notify_hook: false)
        @media.set_anchor(**@anchor) if @anchor
        response = {"type" => @type, "dataPort" => @media.data_port, "controlPort" => @media.control_port}
        response["audioBufferSize"] = @media.audio_buffer_size if @type == 103
        [200, {"streams" => [response]}]
      end

      def setup_remote(stream)
        response = {"streamID" => 1, "type" => 130}
        if !@data_listener && stream.key?("seed")
          if @pairing.prepare_data_cipher(uint(stream["seed"]) || 0)
            @data_listener = TCPServer.new(@local_address, 0)
          end
          response["dataPort"] = @data_listener ? @data_listener.local_address.ip_port : 0
        end
        [200, {"streams" => [response]}]
      end

      def open_event
        @event&.close
        @event = @event_factory.call(local_address: @local_address, cipher: -> { @pairing.event_cipher },
                                     information: -> { @information.info(self) },
                                     periodic: @master ? method(:synchronize_master) : nil, diagnostic: @diagnostic)
        @event.port
      end

      def synchronize_master(notification)
        @volume_controller.synchronize_master_volume(principal: method(:principal?), notification: notification)
      end

      def interface_addresses
        Socket.getifaddrs.filter_map do |interface|
          address = interface.addr
          next unless address&.ip? && interface.netmask && (interface.flags & Socket::IFF_UP) != 0 && (interface.flags & Socket::IFF_LOOPBACK).zero?

          address.ip_address.split("%", 2).first
        end
      end

      def text?(value)
        value.is_a?(String) && value.encoding != Encoding::BINARY
      end

      def uint(value)
        value & ((1 << 64) - 1) if value.is_a?(Integer)
      end

      def close_socket
        @socket.close unless @socket.closed?
      rescue IOError, SystemCallError
        nil
      end
    end
  end
end
