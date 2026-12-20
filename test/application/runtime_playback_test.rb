require "minitest/autorun"
require "socket"
require "timeout"
require "stringio"
require_relative "../audio/ffmpeg_test_support"
ENV["SHAIRPORT2_FFMPEG_ACCESSORS"] ||= FFmpegTestSupport.compile_accessors
require_relative "../audio/pulse_test_support"
require_relative "../transport/audio_wire_fixture"
require "shairport2"
require "shairport2/application/receiver_runtime"
require "shairport2/audio/pulse_output"
require "shairport2/transport/media_session"
require "shairport2/pairing/setup_client"
require "shairport2/timing/clock_sample"

class RuntimePlaybackTest < Minitest::Test
  Pairing = Shairport2::Pairing
  Plist = Shairport2::Protocol::AP2::PropertyList
  Timing = Shairport2::Timing

  class ClockSource
    def open; end
    def send_control(_message); end
    def read
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond)
      Timing::ClockReading.new(:clock_ok, Timing::ClockSample.new(1, now, 0, now - 1_000_000_000))
    end
  end

  class Discovery
    def start; end
    def update(_snapshot); end
    def close; end
  end

  def test_authenticated_control_and_event_negotiation_plays_realtime_audio_to_private_pulse
    skip "Private PipeWire server and parec required" unless PulseTestSupport.available? &&
      ENV.fetch("PATH").split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, "parec")) }

    source = [Array.new(352) { |index| ((index % 40) - 20) * 900 }, Array.new(352) { |index| ((index % 30) - 15) * 1000 }]
    payload = FFmpegTestSupport.alac_packet(sample_rate: 44100, channels: source)
    PulseTestSupport.with_private_server do |environment|
      verify_runtime(environment, stream_type: 96, rate: 44100, frames: 352, channels: 2, packets: [payload])
    end
  end

  def test_authenticated_buffered_surround_setup_plays_aac_and_flushes
    skip "Private PipeWire server and parec required" unless PulseTestSupport.available? &&
      ENV.fetch("PATH").split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, "parec")) }

    packets = FFmpegTestSupport.adts_packets(FFmpegTestSupport.aac_stream(sample_rate: 48000, channels: 8))
                               .map { |packet| packet.byteslice(7..) }
    PulseTestSupport.with_private_server do |environment|
      verify_runtime(environment, stream_type: 103, rate: 48000, frames: 1024, channels: 8, packets: packets)
    end
  end

  private

  def verify_runtime(environment, stream_type:, rate:, frames:, channels:, packets:)
    settings = Shairport2::ConfigurationLoader.load(Shairport2::StartupOptions.parse([]), default_path: "/nonexistent/shairport2-playback-test")
    settings = settings.with(network: settings.network.with(port: 0), output: settings.output.with(sync_master_volume: true),
                             diagnostics: settings.diagnostics.with(statistics_requested: true))
    output = Shairport2::Audio::PulseOutput.new(server: environment.fetch("PULSE_SERVER"), sink: "shairport_test")
    ready = Queue.new
    diagnostics = StringIO.new
    runtime = Shairport2::ReceiverRuntime.new(discovery_factory: ->(**_options) { Discovery.new }, install_signals: false,
                                               on_listening: ->(server) { ready << server }, stderr: diagnostics)
    worker = Thread.new { runtime.call(settings, clock: ClockSource.new, output: output) }
    path = File.join(environment.fetch("XDG_RUNTIME_DIR"), "runtime-monitor.pcm")
    recorder = Process.spawn(environment, "parec", "--raw", "--device=shairport_test.monitor", "--format=s16le",
                             "--rate=44100", "--channels=2", "--latency-msec=20", out: path, err: File::NULL)
    begin
      server = ready.pop(timeout: 4)
      flunk "Runtime failed to listen: #{diagnostics.string}" unless server
      socket = TCPSocket.new("127.0.0.1", server.port)
      control, secret = pair(socket)
      first = plist_request(control, "SETUP", "/", {"timingProtocol" => "PTP", "timingPeerInfo" => {"Addresses" => ["127.0.0.1"]}})
      event_socket = TCPSocket.new("127.0.0.1", first.fetch("eventPort"))
      event = Pairing::EncryptedStream.new(event_socket, cipher: Pairing::ChannelCipher.new(secret: secret, role: :client, channel: :event))
      headers, body = read_message(event)
      assert_equal "POST /command RTSP/1.0", headers.first
      info = Plist.load(body)
      assert_equal "updateInfo", info.fetch("type")
      assert_equal 0x804, info.fetch("value").fetch("statusFlags")
      acknowledge(event)

      stream = plist_request(control, "SETUP", "/", {"streams" => [{"type" => stream_type, "sr" => rate, "spf" => frames, "shk" => AudioWireFixture::KEY}]}).fetch("streams").first
      assert_equal stream_type, stream.fetch("type")
      assert_equal 8 * 1024 * 1024, stream.fetch("audioBufferSize") if stream_type == 103
      status, = request(control, "SET_PARAMETER", "/", body: "volume: -5\r\n", content_type: "text/parameters")
      assert_equal 200, status
      time = Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond) + 450_000_000
      seconds, fraction = time.divmod(1_000_000_000)
      anchor = {"networkTimeTimelineID" => 1, "networkTimeSecs" => seconds, "networkTimeFrac" => (fraction << 64) / 1_000_000_000,
                "rtpTime" => 1000, "rate" => 1}
      status, = request(control, "SETRATEANCHORTI", "/", body: Plist.dump(anchor))
      assert_equal 200, status
      sender = send_media(stream.fetch("dataPort"), stream_type, packets, frames)
      maximum = 0
      Timeout.timeout(5) do
        until maximum > 1000
          maximum = File.binread(path).unpack("s<*").map(&:abs).max || 0
          sleep(0.02)
        end
      end
      assert_operator maximum, :>, 1000
      assert_equal({"streams" => [{"type" => stream_type, "sr" => rate.to_f}]}, plist_request(control, "POST", "/feedback", nil))
      assert_includes PulseTestSupport.pactl(environment, "list", "sink-inputs"), "#{channels}ch"
      if stream_type == 103
        status, = request(control, "FLUSHBUFFERED", "/", body: Plist.dump({"flushUntilSeq" => 50, "flushUntilTS" => 50000}))
        assert_equal 200, status
      end
      PulseTestSupport.pactl(environment, "set-sink-volume", "shairport_test", "50%")
      level = nil
      Timeout.timeout(4) do
        until level && (level - 0.5).abs < 0.001
          _, body = read_message(event)
          update = Plist.load(body)
          assert_equal "sendMediaRemoteCommand", update.fetch("type")
          level = update.fetch("params").fetch("volume")
          acknowledge(event)
        end
      end
      status, = request(control, "TEARDOWN", "/", body: Plist.dump({"streams" => []}))
      assert_equal 200, status
      status, = request(control, "TEARDOWN", "/", body: Plist.dump({}))
      assert_equal 200, status
      server.stop
      assert_equal 0, Timeout.timeout(4) { worker.value }, diagnostics.string
      assert_includes diagnostics.string, "Connection 1: AirPlay 2"
      assert_includes diagnostics.string, "Connection 1: Playback stopped. Total playing time"
    ensure
      sender&.close
      event_socket&.close unless event_socket&.closed?
      socket&.close unless socket&.closed?
      server&.stop if worker.alive?
      Timeout.timeout(5) { worker.join }
      Process.kill("TERM", recorder)
      Process.wait(recorder)
      output.close
    end
  end

  def send_media(port, type, packets, frames)
    sender = type == 96 ? UDPSocket.new : TCPSocket.new("127.0.0.1", port)
    count = type == 96 ? 90 : 40
    ssrc = type == 96 ? 0x0000face : 0x28000000
    count.times do |index|
      wire = AudioWireFixture.encrypt(packets[index % packets.size], ssrc: ssrc, timestamp: 1000 + index * frames, sequence: index + 1)
      if type == 96
        sender.send(wire, 0, "127.0.0.1", port)
      else
        record = [wire.bytesize + 2].pack("n") + wire
        sender.write(record.byteslice(0, 1))
        sender.write(record.byteslice(1..))
      end
    end
    sender
  rescue Exception
    sender&.close
    raise
  end

  def pair(socket)
    pairing = Pairing::SetupClient.new(device_id: "test-controller", transient: true)
    outgoing = pairing.start
    while outgoing
      status, body = request(socket, "POST", "/pair-setup", body: outgoing)
      assert_equal 200, status
      outgoing = pairing.advance(body)
    end
    secret = pairing.result.shared_secret
    [Pairing::EncryptedStream.new(socket, cipher: Pairing::ChannelCipher.new(secret: secret, role: :client, channel: :control)), secret]
  end

  def plist_request(stream, method, path, plist)
    status, body = request(stream, method, path, body: plist ? Plist.dump(plist) : "".b)
    assert_equal 200, status
    Plist.load(body)
  end

  def request(stream, method, path, body: "".b, content_type: "application/octet-stream")
    @sequence = @sequence.to_i + 1
    stream.write("#{method} #{path} RTSP/1.0\r\nCSeq: #{@sequence}\r\nContent-Type: #{content_type}\r\nContent-Length: #{body.bytesize}\r\n\r\n".b + body)
    headers, reply = read_message(stream)
    [headers.first.split[1].to_i, reply]
  end

  def read_message(stream)
    Timeout.timeout(4) do
      bytes = +"".b
      bytes << stream.readpartial(1) until bytes.end_with?("\r\n\r\n")
      headers = bytes.split("\r\n")
      length = headers.find { |line| line.start_with?("Content-Length:") }.split.last.to_i
      body = +"".b
      body << stream.readpartial(length - body.bytesize) until body.bytesize == length
      [headers, body]
    end
  end

  def acknowledge(stream)
    stream.write("RTSP/1.0 200 OK\r\nContent-Length: 0\r\n\r\n")
  end
end
