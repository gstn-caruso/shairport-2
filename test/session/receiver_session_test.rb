require "minitest/autorun"
require "socket"
require "tmpdir"
require "rbconfig"
require "shairport2"
require "shairport2/session/receiver_session"
require "shairport2/protocol/rtsp/message"

class ReceiverSessionTest < Minitest::Test
  S = Shairport2::Session
  Settings = Data.define(:network, :output, :volume, :session)
  Network = Data.define(:airplay_device_id, :password)
  Output = Data.define(:sync_master_volume)
  class Hooks
    attr_reader :calls
    def initialize = @calls = []
    def for_session(cancelled:) = self
    def before_play = @calls << :before_play
    def after_play = @calls << :after_play
    def volume_changed(value) = @calls << [:volume, value]
  end
  class Activity
    attr_reader :calls
    def initialize = @calls = []
    def signify(active, hooks: nil) = @calls << active
  end
  class Clock
    attr_reader :calls
    def initialize = @calls = []
    def open = @calls << :open
    def send_control(value) = @calls << value
  end
  class Media
    attr_reader :options, :calls
    def initialize(**options)
      @options = options
      @calls = []
    end
    def data_port = 10001
    def control_port = 10002
    def audio_buffer_size = 8 * 1024 * 1024
    def playing? = @calls.include?(:start) && !@calls.include?(:stop)
    def input_sample_rate = @options[:sample_rate] || 0
    def start = (@calls << :start; self)
    def stop = @calls << :stop
    def flush(timestamp:) = @calls << [:flush, timestamp]
    def flush_buffered(**options) = @calls << [:buffered, options]
    def set_anchor(**options) = @calls << [:anchor, options]
    def playback_enabled=(enabled)
      @calls << [:enabled, enabled]
    end
  end
  class Event
    attr_reader :closed
    def port = 10003
    def close = @closed = true
  end

  def setup
    settings = Settings.new(Network.new("12:34:56:78:9a:bc", nil), Output.new(false),
      Shairport2::VolumeSettings.new(ignore_volume_control: false, maximum_db: nil, range_db: 0, profile: :dasl_tapered,
                                     hardware_priority: false, default_airplay_volume: -24), nil)
    @settings = settings
    @hooks = Hooks.new
    @activity = Activity.new
    @clock = Clock.new
    @principal = S::PrincipalSession.new(status_flags: 4)
    @shared = Shairport2::Volume::SharedVolumeLevel.new
    @media = []
    @events = []
    @sessions = []
    @session = make_session
  end

  def teardown
    @sessions.each do |session, other|
      session.close
      other.close unless other.closed?
    end
  end

  def test_ptp_setup_negotiates_ports_then_media_and_reference_lifecycle
    status, reply = @session.setup(initial, request)
    assert_equal 200, status
    assert_equal({"eventPort" => 10003, "timingPort" => 0, "timingPeerInfo" => {"Addresses" => ["127.0.0.1", "192.0.2.1"], "ID" => "127.0.0.1"}}, reply)
    assert @session.principal?
    assert_equal "my-group", @session.group_id
    assert_equal true, @session.group_contains_leader
    @session.accept_wire_volume("-12.5extra")
    status, reply = @session.setup(stream(96), request)
    assert_equal 200, status
    assert_equal({"streams" => [{"type" => 96, "dataPort" => 10001, "controlPort" => 10002}]}, reply)
    media = @media.last
    assert_equal 96, media.options[:stream_type]
    assert_equal "k".b * 32, media.options[:key]
    assert_equal 44100, media.options[:sample_rate]
    assert_equal 352, media.options[:frames_per_packet]
    assert_equal [:start], media.calls
    assert_equal [:open, "T 127.0.0.1", "B"], @clock.calls
    assert_equal({"streams" => [{"type" => 96, "sr" => 44100.0}]}, @principal.feedback)
    @session.update_anchor(clock_id: 33, timestamp: 27, time_ns: 300)
    @session.update_anchor(clock_id: nil, timestamp: 28, time_ns: 400)
    @session.change_rate(0)
    @session.flush(9)
    @session.change_rate(1)
    assert_equal [:start, [:anchor, {clock_id: 33, timestamp: 27, time_ns: 300}],
                  [:anchor, {clock_id: 33, timestamp: 28, time_ns: 400}], [:enabled, false], [:flush, 9], [:enabled, true]], media.calls
    @session.stop_playback
    assert_equal :stop, media.calls.last
    assert_equal [[:volume, -12.5], :before_play, [:volume, -12.5], :after_play], @hooks.calls
    assert_equal [true, false, true, false], @activity.calls
    assert_nil @principal.feedback
    assert @session.principal?
    @session.close
    refute @session.principal?
    assert @events.last.closed
  end

  def test_buffered_setup_and_principal_interruption
    @session.setup(initial, request)
    _, response = @session.setup(stream(103), request)
    assert_equal 8 * 1024 * 1024, response.fetch("streams").first.fetch("audioBufferSize")
    assert_equal [true, false], @activity.calls
    first_media = @media.last
    assert_nil first_media.options[:sample_rate]
    assert_equal({"streams" => [{"type" => 103, "sr" => 0.0}]}, @principal.feedback)
    replacement = make_session
    replacement.setup(initial, request)
    refute @session.principal?
    assert replacement.principal?
    assert_equal :stop, first_media.calls.last
    replacement.setup(stream(96), request)
    @session.close
    assert replacement.principal?
    assert @media.last.playing?
  end

  def test_displaced_session_cannot_select_itself_again
    @session.setup(initial, request)
    replacement = make_session
    assert_equal 200, replacement.setup(initial, request).first

    assert_equal 453, @session.setup(initial, request).first
    assert replacement.principal?
    refute @session.principal?
    refute replacement.socket.closed?
  end

  def test_setup_rejects_unsupported_categories_and_invalid_keys_safely
    assert_equal 400, @session.setup({"timingProtocol" => "NTP"}, request).first
    assert_equal 501, @session.setup({"timingProtocol" => "None"}, request).first
    assert_equal 501, @session.setup(stream(96), request).first
    @session.setup(initial, request)
    bad = {"streams" => [{"type" => 96, "shk" => "short".b}]}
    assert_equal 200, @session.setup(bad, request).first
    assert_nil @media.last.options[:key]
  end

  def test_remote_control_only_initial_and_stream_setup
    status, response = @session.setup({"timingProtocol" => "None", "isRemoteControlOnly" => true}, request)
    assert_equal 200, status
    assert_equal({"eventPort" => 10003}, response)
    refute @session.principal?
    status, response = @session.setup({"streams" => [{"type" => 130}]}, request)
    assert_equal 200, status
    assert_equal({"streams" => [{"streamID" => 1, "type" => 130}]}, response)
    status, response = @session.setup({"streams" => [{"type" => 130, "seed" => 12}]}, request)
    assert_equal 200, status
    assert_equal 0, response.fetch("streams").first.fetch("dataPort")
  end

  def test_replacement_cancels_a_blocking_volume_hook_without_committing_its_level
    Dir.mktmpdir do |directory|
      @hooks, ready, release = blocking_hooks(directory, :volume_change)
      first = make_session
      first.setup(initial, request)
      volume = Thread.new { first.accept_wire_volume("-5") }
      begin
        assert wait_until { File.exist?(ready) }, "Volume hook did not start"
        observer = Thread.new { @principal.status_flags }
        assert observer.join(1), "Principal state was locked by the volume hook"
        replacement = make_session
        selection = Thread.new { replacement.setup(initial, request) }
        assert selection.join(1), "Replacement did not cancel the old hook"
        assert_equal 200, selection.value.first
        assert volume.join(1), "The old hook still owns the session"
        assert replacement.principal?
        assert_equal(-24, @shared.current.value)
      ensure
        File.write(release, "")
        [volume, observer, selection].compact.each { |worker| worker.join(2) }
      end
    end
  end

  def test_replacement_cancels_blocking_startup_before_the_old_player_can_start
    Dir.mktmpdir do |directory|
      @hooks, ready, release = blocking_hooks(directory, :before_play)
      first = make_session
      first.setup(initial, request)
      startup = Thread.new { first.setup(stream(96), request) }
      begin
        assert wait_until { File.exist?(ready) }, "Start hook did not start"
        old_media = @media.last
        replacement = make_session
        selection = Thread.new { replacement.setup(initial, request) }
        assert selection.join(1), "Replacement did not interrupt startup"
        assert startup.join(1), "Startup still owns the old session"
        assert replacement.principal?
        refute_includes old_media.calls, :start
        assert_includes old_media.calls, :stop
      ensure
        File.write(release, "")
        [startup, selection].compact.each { |worker| worker.join(2) }
      end
    end
  end

  private

  def wait_until(timeout = 2)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until yield
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.005
    end
    true
  end

  def blocking_hooks(directory, option)
    script = File.join(directory, "wait.rb")
    ready = File.join(directory, "ready")
    release = File.join(directory, "release")
    File.write(script, "File.write(ARGV[0], Process.pid); sleep(0.005) until File.exist?(ARGV[1])")
    settings = Shairport2::SessionHooks.new(before_play: nil, after_play: nil, before_active: nil,
      after_active: nil, volume_change: nil, unfixable_error: nil, wait_for_completion: true, start_returns_output: false)
    settings = settings.with(**{option => "#{RbConfig.ruby} #{script} #{ready} #{release}"})
    [Shairport2::CommandHooks.new(settings), ready, release]
  end

  def initial
    {"timingProtocol" => "PTP", "timingPeerInfo" => {"Addresses" => []}, "groupUUID" => "my-group", "groupContainsGroupLeader" => true}
  end

  def stream(type)
    {"streams" => [{"type" => type, "sr" => 44100, "spf" => 352, "shk" => "k".b * 32}]}
  end

  def request
    Shairport2::Protocol::RTSP::Request.new(method: "SETUP")
  end

  def make_session
    listener = TCPServer.new("127.0.0.1", 0)
    other = TCPSocket.new("127.0.0.1", listener.local_address.ip_port)
    socket = listener.accept
    listener.close
    session = S::ReceiverSession.new(socket: socket, settings: @settings, principal: @principal,
      clock: @clock, output: nil, shared_volume: @shared, shared_timing: nil, directory: Shairport2::Pairing::Directory.new,
      hooks: @hooks, activity: @activity, information: nil,
      media_factory: ->(**options) { Media.new(**options).tap { |media| @media << media } },
      event_factory: ->(**_options) { Event.new.tap { |event| @events << event } },
      addresses: -> { ["192.0.2.1"] })
    @sessions << [session, other]
    session
  end
end
