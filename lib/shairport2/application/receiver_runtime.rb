require_relative "device_identity"
require_relative "command_hooks"
require_relative "../monitoring/activity_monitor"
require_relative "../monitoring/runtime_diagnostics"
require_relative "../monitoring/unfixable_error"
require_relative "../session/receiver_session"
require_relative "../protocol/rtsp/information"
require_relative "../protocol/rtsp/router"
require_relative "../protocol/rtsp/conversation"
require_relative "../protocol/rtsp/server"
require_relative "../timing/shared_rtp_timing_settings"

module Shairport2
  class ReceiverRuntime
    def initialize(discovery_factory: method(:create_discovery), event_factory: method(:create_event), media_factory: nil,
                   install_signals: true, on_listening: ->(_server) {}, stderr: $stderr)
      @discovery_factory = discovery_factory
      @event_factory = event_factory
      @media_factory = media_factory
      @install_signals = install_signals
      @on_listening = on_listening
      @stderr = stderr
    end

    def call(settings, clock:, output:)
      media_factory = @media_factory || load_media_factory
      identity = DeviceIdentity.from(settings.network)
      public_key = Pairing::Crypto::Ed25519Key.for_device_id(identity.device_id).public_key
      logger = Monitoring::RuntimeDiagnostics.new(settings: settings.diagnostics, stderr: @stderr)
      server = nil
      hooks = CommandHooks.new(settings.session.hooks, warning: ->(message) { logger.call(:warning, message) },
                               cancelled: -> { server&.stopping? })
      unfixable = Monitoring::UnfixableError.new(configured: !!settings.session.hooks.unfixable_error, hooks: hooks,
                                                diagnostic: logger, stop: -> { server&.stop })
      diagnostic = lambda do |kind, detail|
        if kind == :unfixable_error
          reason, phase = Array(detail)
          unfixable.report(reason.to_s, phase: phase || :preroll)
        else
          logger.call(kind, detail, location: caller_locations(1, 1).first)
        end
      end
      activity = Monitoring::ActivityMonitor.new(timeout: settings.session.active_state_timeout_seconds, hooks: hooks)
      discovery = @discovery_factory.call(network: settings.network, identity: identity, public_key: public_key, diagnostic: diagnostic)
      principal = Session::PrincipalSession.new(status_flags: identity.status_flags, publish: discovery.method(:update))
      information = Protocol::RTSP::Information.new(settings: settings, identity: identity, public_key: public_key, state: principal)
      shared_volume = Volume::SharedVolumeLevel.new(Volume::AirPlayVolume.new(settings.volume.default_airplay_volume))
      shared_timing = Timing::SharedRtpTimingSettings.new(settings.output.buffers.latency_offset_seconds)
      directory = Pairing::Directory.new
      factory = lambda do |socket, connection_id|
        session = Session::ReceiverSession.new(socket: socket, settings: settings, principal: principal, clock: clock, output: output,
                                               shared_volume: shared_volume, shared_timing: shared_timing, directory: directory,
                                               hooks: hooks, activity: activity, information: information, media_factory: media_factory,
                                               event_factory: @event_factory, diagnostic: diagnostic, connection_id: connection_id)
        router = Protocol::RTSP::Router.new(session: session, information: information, source_version: settings.network.srcvers)
        Protocol::RTSP::Conversation.new(session: session, router: router, diagnostic: diagnostic)
      end
      timeout = settings.session.timeout_seconds unless settings.session.timeout_disabled
      server = Protocol::RTSP::Server.new(port: settings.network.port, conversation_factory: factory, timeout_seconds: timeout,
                                           diagnostic: diagnostic)
      previous_signals = install_traps(server) if @install_signals
      discovery.start
      @on_listening.call(server)
      server.run
      unfixable.failed? ? 1 : 0
    rescue StandardError, LoadError => error
      if diagnostic
        diagnostic.call(:fatal, error.message)
      else
        @stderr.puts("fatal error: #{error.message}")
      end
      1
    ensure
      begin
        server&.close
      ensure
        begin
          discovery&.close
        ensure
          activity&.close
          previous_signals&.each { |signal, handler| Signal.trap(signal, handler) }
        end
      end
    end

    private

    def load_media_factory
      require_relative "../transport/media_session"
      Native::FFmpeg.av_log_set_level(Native::FFmpeg::ERROR_LOG_LEVEL)
      Transport::MediaSession.method(:new)
    end

    def create_event(**options)
      require_relative "../protocol/ap2/event_channel"
      Protocol::AP2::EventChannel.new(**options)
    end

    def create_discovery(**options)
      require_relative "../discovery/avahi_publisher"
      Discovery::AvahiPublisher.new(**options)
    end

    def install_traps(server)
      %w[INT TERM].to_h { |signal| [signal, Signal.trap(signal) { server.stop }] }
    end

  end
end
