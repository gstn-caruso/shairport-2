require "minitest/autorun"
require "socket"
require "timeout"
require "stringio"
require "tmpdir"
require "shairport2"
require "shairport2/application/receiver_runtime"

class ReceiverRuntimeTest < Minitest::Test
  Plist = Shairport2::Protocol::AP2::PropertyList
  class Discovery
    attr_reader :calls
    def initialize = @calls = []
    def start = @calls << :start
    def update(snapshot) = @calls << snapshot
    def close = @calls << :close
  end
  class Clock
    attr_reader :calls
    def initialize = @calls = []
    def open = @calls << :open
    def send_control(message) = @calls << message
  end
  Event = Struct.new(:port) do
    def close; end
  end

  class Media
    attr_reader :calls
    def initialize(**_options) = @calls = []
    def start = @calls << :start
    def stop = @calls << :stop
    def data_port = 1234
    def control_port = 1235
    def playing? = @calls.last == :start
    def input_sample_rate = 44100
  end

  def test_runtime_owns_listener_and_session_resources_and_dispatches_wire_setup
    Dir.mktmpdir do |directory|
      environment = Shairport2::ConfigurationEnvironment.new(hostname: "test", package_version: "7.1.0", detailed_version: "7.1.0",
        firmware_version: "7.1.0", hardware_address: [0, 1, 2, 3, 4, 5], endianness: :little, timing_interface_name: "/test", interface_index: ->(_) { 0 })
      options = Shairport2::StartupOptions.parse([])
      settings = Shairport2::ConfigurationLoader.load(options, default_path: File.join(directory, "missing.conf"), environment: environment)
      settings = settings.with(network: settings.network.with(port: 0), output: settings.output.with(sync_master_volume: false))
      discovery = Discovery.new
      clock = Clock.new
      media = []
      ready = Queue.new
      runtime = Shairport2::ReceiverRuntime.new(discovery_factory: ->(**_options) { discovery },
        event_factory: ->(**_options) { Event.new(1236) }, media_factory: ->(**options) { Media.new(**options).tap { |item| media << item } },
        install_signals: false, on_listening: ->(server) { ready << server }, stderr: StringIO.new)
      worker = Thread.new { runtime.call(settings, clock: clock, output: nil) }
      begin
        server = Timeout.timeout(3) { ready.pop }
        client = TCPSocket.new("127.0.0.1", server.port)
        response = exchange(client, "GET", "/info", 1)
        assert_equal 200, response[:status]
        assert_equal "00:01:02:03:04:05", Plist.load(response[:body]).fetch("deviceID")
        response = exchange(client, "SETUP", "/", 2, {"timingProtocol" => "PTP", "timingPeerInfo" => {}, "groupUUID" => "group"})
        assert_equal 200, response[:status]
        assert_equal 1236, Plist.load(response[:body]).fetch("eventPort")
        response = exchange(client, "SETUP", "/", 3, {"streams" => [{"type" => 96, "shk" => "k".b * 32, "sr" => 44100}]})
        assert_equal({"streams" => [{"type" => 96, "dataPort" => 1234, "controlPort" => 1235}]}, Plist.load(response[:body]))
        response = exchange(client, "POST", "/feedback", 4)
        assert_equal({"streams" => [{"type" => 96, "sr" => 44100.0}]}, Plist.load(response[:body]))
        assert_equal [:start], media.first.calls
        assert_equal "group", discovery.calls.last.group_id
        server.stop
        assert_equal 0, Timeout.timeout(3) { worker.value }
        assert_equal [:start, :stop], media.first.calls
        assert_equal [:open, "T 127.0.0.1", "B", "E"], clock.calls
        assert_equal :close, discovery.calls.last
      ensure
        client&.close
        server&.stop if worker.alive?
        Timeout.timeout(3) { worker.join }
      end
    end
  end

  private

  def exchange(socket, method, path, sequence, plist = nil)
    body = plist ? Plist.dump(plist) : "".b
    socket.write("#{method} #{path} RTSP/1.0\r\nCSeq: #{sequence}\r\nContent-Length: #{body.bytesize}\r\n\r\n".b + body)
    Timeout.timeout(3) do
      status = socket.gets.split[1].to_i
      headers = {}
      loop do
        line = socket.gets.strip
        break if line.empty?

        key, value = line.split(": ", 2)
        headers[key] = value
      end
      {status: status, body: socket.read(headers.fetch("Content-Length").to_i)}
    end
  end
end
