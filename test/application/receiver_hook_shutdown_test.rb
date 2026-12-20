require "minitest/autorun"
require "socket"
require "timeout"
require "stringio"
require "tmpdir"
require "rbconfig"
require "shairport2"
require "shairport2/application/receiver_runtime"

class ReceiverHookShutdownTest < Minitest::Test
  Plist = Shairport2::Protocol::AP2::PropertyList

  class Discovery
    def start; end
    def update(snapshot); end
    def close; end
  end

  class Clock
    def open; end
    def send_control(message); end
  end

  Event = Struct.new(:port) do
    def close; end
  end

  class Media
    attr_reader :started, :stopped

    def start = @started = true
    def stop = @stopped = true
    def data_port = 1234
    def control_port = 1235
  end

  def test_shutdown_interrupts_blocking_before_play_hook
    shutdown_during_hook(:before_play) do |client, media|
      send_stream_setup(client)
      -> { refute media.first.started; assert media.first.stopped }
    end
  end

  def test_shutdown_interrupts_blocking_volume_update_hook
    shutdown_during_hook(:volume_change) do |client, _media|
      send_request(client, "SET_PARAMETER", "volume: -15\r\n", "text/parameters")
      -> {}
    end
  end

  def test_shutdown_interrupts_blocking_before_active_hook
    shutdown_during_hook(:before_active) do |client, media|
      send_stream_setup(client)
      -> { refute media.first.started; assert media.first.stopped }
    end
  end

  private

  def shutdown_during_hook(option)
    Dir.mktmpdir do |directory|
      script = File.join(directory, "wait.rb")
      ready = File.join(directory, "ready")
      release = File.join(directory, "release")
      File.write(script, "File.write(ARGV[0], Process.pid); sleep(0.005) until File.exist?(ARGV[1])")
      command = "#{RbConfig.ruby} #{script} #{ready} #{release}"
      settings = settings_with_hook(directory, option, command)
      media = []
      listening = Queue.new
      runtime = Shairport2::ReceiverRuntime.new(discovery_factory: ->(**) { Discovery.new },
        event_factory: ->(**) { Event.new(1236) }, media_factory: ->(**) { Media.new.tap { |item| media << item } },
        install_signals: false, on_listening: ->(server) { listening << server }, stderr: StringIO.new)
      worker = Thread.new { runtime.call(settings, clock: Clock.new, output: nil) }
      begin
        server = Timeout.timeout(3) { listening.pop }
        client = TCPSocket.new("127.0.0.1", server.port)
        send_request(client, "SETUP", Plist.dump({"timingProtocol" => "PTP", "timingPeerInfo" => {}}))
        assert_equal 200, read_response(client)
        verify_cleanup = yield(client, media)
        assert wait_until { File.exist?(ready) && !File.empty?(ready) }, "Hook did not start"
        pid = Integer(File.read(ready))
        server.stop
        assert worker.join(2), "Server did not shut down while the command was blocked"
        assert_equal 0, worker.value
        verify_cleanup.call
        File.write(release, "")
        assert wait_until { !process_alive?(pid) }, "Child process was not reaped"
      ensure
        File.write(release, "")
        client&.close
        server&.stop if worker.alive?
        worker.join(3)
      end
    end
  end

  def settings_with_hook(directory, option, command)
    environment = Shairport2::ConfigurationEnvironment.new(hostname: "test", package_version: "7.1.0",
      detailed_version: "7.1.0", firmware_version: "7.1.0", hardware_address: [0, 1, 2, 3, 4, 5],
      endianness: :little, timing_interface_name: "/test", interface_index: ->(_) { 0 })
    settings = Shairport2::ConfigurationLoader.load(Shairport2::StartupOptions.parse([]),
      default_path: File.join(directory, "missing.conf"), environment: environment)
    hooks = settings.session.hooks.with(wait_for_completion: true, **{option => command})
    settings.with(network: settings.network.with(port: 0), output: settings.output.with(sync_master_volume: false),
                  session: settings.session.with(hooks: hooks))
  end

  def send_stream_setup(client)
    send_request(client, "SETUP", Plist.dump({"streams" => [{"type" => 96, "shk" => "k".b * 32, "sr" => 44100}]}))
  end

  def send_request(client, method, body, content_type = "application/x-apple-binary-plist")
    client.write("#{method} / RTSP/1.0\r\nCSeq: 1\r\nContent-Type: #{content_type}\r\n" \
                 "Content-Length: #{body.bytesize}\r\n\r\n".b + body)
  end

  def read_response(client)
    Timeout.timeout(3) do
      status = client.gets.split[1].to_i
      headers = {}
      loop do
        line = client.gets.strip
        break if line.empty?

        key, value = line.split(": ", 2)
        headers[key] = value
      end
      client.read(headers.fetch("Content-Length").to_i)
      status
    end
  end

  def wait_until(timeout = 2)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until yield
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep 0.005
    end
    true
  end

  def process_alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end
end
