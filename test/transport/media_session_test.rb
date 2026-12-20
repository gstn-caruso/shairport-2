require "minitest/autorun"
require "socket"
require_relative "../audio/ffmpeg_test_support"
ENV["SHAIRPORT2_FFMPEG_ACCESSORS"] ||= FFmpegTestSupport.compile_accessors
require_relative "audio_wire_fixture"
require_relative "../audio/pulse_test_support"
require "shairport2/audio/pulse_output"
require "shairport2/transport/media_session"
require "shairport2/configuration/configuration_loader"
require "shairport2/application/startup_options"

class MediaSessionTest < Minitest::Test
  Transport = Shairport2::Transport
  Timing = Shairport2::Timing
  Volume = Shairport2::Volume

  class ClockSource
    def read
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond)
      Timing::ClockReading.new(:clock_ok, Timing::ClockSample.new(1, now, 0, now - 1_000_000_000))
    end
  end

  class Output
    def initialize
      @mutex = Mutex.new
      @nonzero = false
    end

    def supports_output?(candidate)
      candidate.sample_format == :s32_le
    end

    def configure(**settings)
      @frame_bytes = settings.fetch(:channels) * 4
      %w[FL FR].first(settings.fetch(:channels))
    end

    def poll; end
    def latency_frames = 0

    def play(bytes)
      @mutex.synchronize { @nonzero ||= bytes.bytes.any?(&:positive?) }
      bytes.bytesize / @frame_bytes
    end

    def flush; end

    def nonzero?
      @mutex.synchronize { @nonzero }
    end
  end

  def settings
    Shairport2::ConfigurationLoader.load(Shairport2::StartupOptions.parse([]), default_path: "/nonexistent/shairport2-media-test")
  end

  def wait_for_play(output)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    until output.nonzero?
      flunk "Playback did not submit nonzero PCM" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      sleep(0.005)
    end
  end

  def test_realtime_session_binds_receive_ports_and_plays_authenticated_alac
    output = Output.new
    configuration = settings
    configuration = configuration.with(diagnostics: configuration.diagnostics.with(statistics_requested: true))
    reports = Queue.new
    priorities = Queue.new
    scheduling = Transport::RealtimeScheduling.new(scheduler: ->(priority) { priorities << [Thread.current.name, priority] })
    session = Transport::MediaSession.new(settings: configuration, output: output, volume: Volume::VolumeControl.new,
      clock_source: ClockSource.new, local_address: "127.0.0.1", stream_type: 96, key: AudioWireFixture::KEY,
      sample_rate: 44_100, frames_per_packet: 352, connection_id: 42, client_name: "Test Sender",
      diagnostic: ->(kind, detail) { reports << detail if kind == :statistics }, realtime_scheduling: scheduling)
    session.start
    assert session.playing?
    assert_equal 44_100, session.input_sample_rate
    assert_raises(Transport::TransportError) { session.start }
    assert session.playing?
    assert_operator session.data_port, :>, 0
    assert_operator session.control_port, :>, 0
    sender = UDPSocket.new
    channels = [Array.new(352) { |i| (i - 176) * 30 }, Array.new(352, 1000)]
    payload = FFmpegTestSupport.alac_packet(sample_rate: 44_100, channels: channels)
    anchor_ns = Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond) + 1_000_000_000
    anchor = [0x10, 0xd7, 0, 0, 12_025, anchor_ns, 89_200, 1].pack("C4NQ>NQ>")
    sender.send(anchor, 0, "127.0.0.1", session.control_port)
    [1, 3].each do |sequence|
      wire = AudioWireFixture.encrypt(payload, ssrc: 0x0000face,
        timestamp: 1000 + (sequence - 1) * 352, sequence: sequence)
      sender.send(wire, 0, "127.0.0.1", session.data_port)
    end
    request = nil
    (4..20).each do |sequence|
      wire = AudioWireFixture.encrypt(payload, ssrc: 0x0000face,
        timestamp: 1000 + (sequence - 1) * 352, sequence: sequence)
      sender.send(wire, 0, "127.0.0.1", session.data_port)
      if IO.select([sender], nil, nil, 0.03)
        request = sender.recv(8).unpack1("H*")
        break
      end
    end
    assert_equal "80d5000100020001", request
    wait_for_play(output)
    assert output.nonzero?
    assert_equal ["player_42", 3], priorities.pop(true)
    assert priorities.empty?
    session.stop
    refute session.playing?
    snapshot = session.statistics_snapshot
    assert_operator snapshot.packets, :>=, 4
    assert_operator snapshot.resends, :>=, 1
    assert_operator snapshot.play_number, :>=, 1
    assert_operator snapshot.frames, :>=, 1
    messages = []
    messages << reports.pop until reports.empty?
    assert messages.any? { |line| line.include?("Connection 42: AirPlay 2 Realtime playback.") && line.include?("Test Sender") }
    assert messages.any? { |line| line.start_with?("Connection 42: Playback stopped.") }
  ensure
    session&.stop
    session&.stop
    sender&.close
  end

  def test_buffered_session_accepts_fragmented_tcp_and_resumes_with_authenticated_audio
    output = Output.new
    priorities = Queue.new
    scheduling = Transport::RealtimeScheduling.new(scheduler: ->(priority) { priorities << [Thread.current.name, priority] })
    session = Transport::MediaSession.new(settings: settings, output: output, volume: Volume::VolumeControl.new,
      clock_source: ClockSource.new, local_address: "127.0.0.1", stream_type: 103, key: AudioWireFixture::KEY,
      realtime_scheduling: scheduling)
    session.start
    assert_equal 8 * 1024 * 1024, session.audio_buffer_size
    stream = FFmpegTestSupport.aac_stream(sample_rate: 48_000, channels: 2)
    packets = FFmpegTestSupport.adts_packets(stream)
    session.set_anchor(clock_id: 1, timestamp: 1000,
      time_ns: Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond) + 260_000_000)
    session.playback_enabled = true
    socket = TCPSocket.new("127.0.0.1", session.data_port)
    packets.each_with_index do |packet, index|
      wire = AudioWireFixture.encrypt(packet.byteslice(7..), ssrc: 0x17000000,
        timestamp: 1000 + index * 1024, sequence: index + 1)
      record = [wire.bytesize + 2].pack("n") + wire
      socket.write(record.byteslice(0, 1))
      socket.write(record.byteslice(1..))
    end
    wait_for_play(output)
    assert_equal 48_000, session.input_sample_rate
    assert_equal [["ap2_ba_0", 2], ["player_0", 3]], 2.times.map { priorities.pop(true) }.sort
    assert priorities.empty?
    assert_operator session.statistics_snapshot.minimum_buffered_bytes, :>=, 0
    session.playback_enabled = false
    refute session.playback_enabled?
    assert session.playing?
    session.flush_buffered(until_sequence: 10, until_timestamp: 20_000)
    assert output.nonzero?
  ensure
    session&.stop
    socket&.close
  end

  def test_realtime_session_outputs_nonzero_pcm_to_private_pulse_monitor
    verify_private_playback(stream_type: 96, rate: 44_100, frames: 352, channels: 2) do |session|
      source = [Array.new(352) { |i| ((i % 40) - 20) * 900 },
                Array.new(352) { |i| (i % 30 - 15) * 1000 }]
      payload = FFmpegTestSupport.alac_packet(sample_rate: 44_100, channels: source)
      session.set_anchor(clock_id: 1, timestamp: 1000,
        time_ns: Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond) + 450_000_000)
      sender = UDPSocket.new
      begin
        90.times do |index|
          wire = AudioWireFixture.encrypt(payload, ssrc: 0x0000face, timestamp: 1000 + index * 352,
                                          sequence: index + 1)
          sender.send(wire, 0, "127.0.0.1", session.data_port)
        end
      ensure
        sender.close
      end
    end
  end

  def test_buffered_surround_session_outputs_nonzero_pcm_to_private_pulse_monitor
    verify_private_playback(stream_type: 103, rate: nil, frames: nil, channels: 8) do |session|
      stream = FFmpegTestSupport.aac_stream(sample_rate: 48_000, channels: 8)
      packets = FFmpegTestSupport.adts_packets(stream)
      session.set_anchor(clock_id: 1, timestamp: 1000,
        time_ns: Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond) + 450_000_000)
      session.playback_enabled = true
      socket = TCPSocket.new("127.0.0.1", session.data_port)
      begin
        40.times do |index|
          packet = packets[index % packets.size]
          wire = AudioWireFixture.encrypt(packet.byteslice(7..), ssrc: 0x28000000,
            timestamp: 1000 + index * 1024, sequence: index + 1)
          socket.write([wire.bytesize + 2].pack("n") + wire)
        end
      ensure
        socket.close
      end
    end
  end

  def test_concurrent_stop_before_buffered_sender_connects
    output = Output.new
    session = Transport::MediaSession.new(settings: settings, output: output, volume: Volume::VolumeControl.new,
      clock_source: ClockSource.new, local_address: "127.0.0.1", stream_type: 103, key: AudioWireFixture::KEY)
    session.start
    assert session.playing?
    data_port = session.data_port
    threads = Array.new(2) { Thread.new { session.stop } }
    Timeout.timeout(2) { threads.each(&:value) }
    refute session.playing?
    assert_raises(Errno::ECONNREFUSED) { TCPSocket.new("127.0.0.1", data_port) }
    assert_raises(Transport::TransportError) { session.start }
  ensure
    session&.stop
    threads&.each(&:join)
  end

  def test_ipv6_local_bind_and_stop_before_start
    session = Transport::MediaSession.new(settings: settings, output: Output.new, volume: Volume::VolumeControl.new,
      clock_source: ClockSource.new, local_address: "::1", stream_type: 96, key: AudioWireFixture::KEY)
    assert_operator session.control_port, :>, 0
    assert_operator session.data_port, :>, 0
    refute session.playing?
    session.stop
    refute session.playing?
    assert_raises(Transport::TransportError) { session.start }
  rescue Errno::EAFNOSUPPORT, Errno::EADDRNOTAVAIL
    skip "IPv6 loopback unavailable"
  ensure
    session&.stop
  end

  private

  def verify_private_playback(stream_type:, rate:, frames:, channels:)
    skip "Private PipeWire server and parec required" unless PulseTestSupport.available? &&
      ENV.fetch("PATH").split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, "parec")) }

    PulseTestSupport.with_private_server do |environment|
      output = Shairport2::Audio::PulseOutput.new(server: environment.fetch("PULSE_SERVER"), sink: "shairport_test")
      session = Transport::MediaSession.new(settings: settings, output: output, volume: Volume::VolumeControl.new,
        clock_source: ClockSource.new, local_address: "127.0.0.1", stream_type: stream_type, key: AudioWireFixture::KEY,
        sample_rate: rate, frames_per_packet: frames)
      path = File.join(environment.fetch("XDG_RUNTIME_DIR"), "monitor.pcm")
      recorder = Process.spawn(environment, "parec", "--raw", "--device=shairport_test.monitor",
        "--format=s16le", "--rate=44100", "--channels=2", "--latency-msec=20", out: path, err: File::NULL)
      begin
        session.start
        yield session
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 4
        maximum = 0
        until maximum > 1000
          captured = File.binread(path)
          maximum = captured.unpack("s<*").map(&:abs).max || 0
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            flunk "Private Pulse monitor captured only silence (#{captured.bytesize} bytes)"
          end
          sleep(0.02)
        end
        assert_operator maximum, :>, 1000
        assert_includes PulseTestSupport.pactl(environment, "list", "sink-inputs"), "#{channels}ch"
      ensure
        begin
          Process.kill("TERM", recorder)
          Process.wait(recorder)
        ensure
          session.stop
          output.close
        end
      end
    end
  end
end
