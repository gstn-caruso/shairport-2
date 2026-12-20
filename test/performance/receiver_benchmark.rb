# Optional synthetic comparison. Use run-private.sh to create the test namespace.
require "etc"
require "fileutils"
require "rbconfig"
require "socket"
require "timeout"
require "json"
require "open3"
require_relative "../audio/pulse_test_support"
require_relative "../audio/ffmpeg_test_support"
require_relative "../transport/audio_wire_fixture"
require_relative "../protocol/reference_rtsp_check"
require "shairport2/timing/shared_clock_memory"

class PlaybackBenchmark < ReferenceRtspCheck
  ROOT = File.expand_path("../..", __dir__)
  CAPTURE_RATE = 48_000
  CAPTURE_BLOCK = CAPTURE_RATE / 50
  MONOTONIC = Process::CLOCK_MONOTONIC
  RAW = Process::CLOCK_MONOTONIC_RAW
  RUBY_MODES = {
    "interpreter" => %w[--disable-yjit --disable-zjit],
    "yjit" => %w[--disable-zjit --yjit],
    "zjit" => %w[--disable-yjit --zjit]
  }.freeze

  def initialize(reference, duration, mode, directory, implementation, verbosity, ruby_mode)
    @reference = File.expand_path(reference)
    @duration = duration
    @modes = mode == "both" ? %w[alac aac] : [mode]
    @directory = File.expand_path(directory)
    @implementation = implementation
    @verbosity = verbosity
    @ruby_mode = ruby_mode
    @clock_start = raw - 2_000_000_000
  end

  def run
    raise "Run this benchmark with run-private.sh" unless ENV["SHAIRPORT2_PRIVATE_BENCHMARK"] == "1"
    raise "Private PipeWire test tools required" unless PulseTestSupport.available?
    raise "Expected a new or empty output directory" if Dir.exist?(@directory) && !Dir.empty?(@directory)
    FileUtils.mkdir_p(@directory)
    memory = Shairport2::Timing::SharedClockMemory.create
    clock = Thread.new do
      loop do
        memory.publish(Shairport2::Timing::ClockSample.new(1, raw, 0, @clock_start))
        sleep 0.01
      end
    end
    results = []
    commands = {}
    commands["native"] = [@reference] unless @implementation == "ruby"
    commands["ruby"] = ruby_command unless @implementation == "native"
    @modes.each do |mode|
      workload = wire_packets(mode)
      commands.each do |name, command|
        PulseTestSupport.with_private_server do |environment|
          results << exercise_receiver(name, command, mode, workload, environment)
          File.write(File.join(@directory, "results.json"), JSON.pretty_generate(results))
        end
      end
    end
  ensure
    clock&.kill
    clock&.join
    memory&.close
  end

  private

  def ruby_command
    options = RUBY_MODES.fetch(@ruby_mode)
    probe = <<~RUBY_PROBE
      enabled = []
      enabled << "yjit" if defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?
      enabled << "zjit" if defined?(RubyVM::ZJIT) && RubyVM::ZJIT.enabled?
      print enabled.empty? ? "interpreter" : enabled.join("+")
    RUBY_PROBE
    actual, error, status = Open3.capture3(RbConfig.ruby, *options, "-e", probe)
    unless status.success? && actual == @ruby_mode
      raise "Requested Ruby mode #{@ruby_mode}, but #{RbConfig.ruby} reports #{actual.inspect}: #{error}"
    end

    [RbConfig.ruby, *options, File.join(ROOT, "bin/shairport-2")]
  end

  def raw
    Process.clock_gettime(RAW, :nanosecond)
  end

  def mono
    Process.clock_gettime(MONOTONIC)
  end

  def wire_packets(mode)
    if mode == "alac"
      rate = 44_100
      frames = 352
      type = 96
      ssrc = 0x0000face
      samples = [Array.new(frames) { |i| (12_000 * Math.sin(2 * Math::PI * i / 88)).to_i }] * 2
      payloads = [FFmpegTestSupport.alac_packet(sample_rate: rate, channels: samples)]
    else
      rate = 48_000
      frames = 1024
      type = 103
      ssrc = 0x17000000
      stream = FFmpegTestSupport.command("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=48000",
        "-t", "2.08", "-ac", "2", "-c:a", "aac", "-b:a", "192k", "-f", "adts", "pipe:1")
      payloads = FFmpegTestSupport.adts_packets(stream).drop(2).map { |packet| packet.byteslice(7..) }
    end
    count = (@duration * rate / frames).ceil
    packets = Array.new(count) do |index|
      header = [index + 1, 1000 + index * frames, ssrc].pack("N3")
      suffix = [index + 1].pack("Q>")
      encrypted = Pairing::Crypto.chacha20_poly1305_encrypt(key: AudioWireFixture::KEY, nonce: "\0" * 4 + suffix,
        plaintext: payloads[index % payloads.size], aad: header.byteslice(4, 8))
      wire = header + encrypted + suffix
      type == 103 ? [wire.bytesize + 2].pack("n") + wire : wire
    end
    {rate: rate, frames: frames, type: type, packets: packets}
  end

  def exercise_receiver(name, command, mode, workload, environment)
    label = "#{name}-#{mode}"
    puts "#{label}: starting #{@duration}s encrypted synthetic stream"
    port = TCPServer.open("127.0.0.1", 0) { |listener| listener.local_address.ip_port }
    config = File.join(@directory, "#{label}.conf")
    log = File.join(@directory, "#{label}.log")
    pcm = File.join(@directory, "#{label}.pcm")
    File.write(config, <<~CONF)
      general = { name = "Performance Test"; port = #{port}; airplay_device_id = 0x001122334455L; };
      pulseaudio = { server = "#{environment.fetch('PULSE_SERVER')}"; sink = "shairport_test"; sync_master_volume = "no"; };
      diagnostics = { log_verbosity = #{@verbosity}; statistics = "yes"; };
    CONF
    pid = Process.spawn(environment, *command, "--config", config, out: log, err: [:child, :out], chdir: ROOT)
    socket = nil
    wait_until(15) do
      socket = TCPSocket.new("127.0.0.1", port)
      true
    rescue Errno::ECONNREFUSED
      false
    end
    wait_until(10) do
      published, _, status = Open3.capture3("avahi-browse", "-rtp", "_airplay._tcp")
      status.success? && published.include?(";#{port};")
    end
    @sequence = 0
    pairing = Pairing::SetupClient.new(device_id: "performance-controller", transient: true)
    outgoing = pairing.start
    while outgoing
      outgoing = pairing.advance(checked(socket, "POST", "/pair-setup", body: outgoing)[:body])
    end
    secret = pairing.result.shared_secret
    control = Pairing::EncryptedStream.new(socket, cipher: Pairing::ChannelCipher.new(secret: secret, role: :client, channel: :control))
    setup = plist(control, "SETUP", {"timingProtocol" => "PTP", "timingPeerInfo" => {"Addresses" => ["127.0.0.1"]}})
    event_socket = TCPSocket.new("127.0.0.1", setup.fetch("eventPort"))
    event = Pairing::EncryptedStream.new(event_socket, cipher: Pairing::ChannelCipher.new(secret: secret, role: :client, channel: :event))
    event_thread = Thread.new do
      loop do
        read_message(event)
        event.write("RTSP/1.0 200 OK\r\nContent-Length: 0\r\n\r\n")
      rescue Timeout::Error
        next
      rescue EOFError, IOError, SystemCallError
        break
      end
    end
    stream = plist(control, "SETUP", {"streams" => [{"type" => workload[:type], "sr" => workload[:rate], "spf" => workload[:frames], "shk" => AudioWireFixture::KEY}]}).fetch("streams").first
    checked(control, "SET_PARAMETER", body: "volume: 0\r\n", headers: {"Content-Type" => "text/parameters"})
    udp = workload[:type] == 96
    sender = udp ? UDPSocket.new : TCPSocket.new("127.0.0.1", stream.fetch("dataPort"))
    control_udp = UDPSocket.new if udp
    recording_begin = raw
    recorder = Process.spawn(environment, "parec", "--raw", "--device=shairport_test.monitor", "--format=s16le",
      "--rate=#{CAPTURE_RATE}", "--channels=2", "--latency-msec=20", out: pcm, err: File.join(@directory, "#{label}.recorder.log"))
    wait_until(3) { File.size?(pcm) }
    # The synthetic timeline and receiver's local CLOCK_MONOTONIC_RAW share a
    # zero offset. Give the receiver 1.5 seconds of initial buffer lead.
    anchor = raw + 1_500_000_000
    seconds, fraction = anchor.divmod(1_000_000_000)
    checked(control, "SETRATEANCHORTI", plist: {"networkTimeSecs" => seconds, "networkTimeFrac" => (fraction << 64) / 1_000_000_000,
      "networkTimeTimelineID" => 1, "rtpTime" => 1000, "rate" => 1})
    anchor_packet = [0x10, 0xd7, 0, 0, 12_025, anchor, 89_200, 1].pack("C4NQ>NQ>")
    control_udp&.send(anchor_packet, 0, "127.0.0.1", stream.fetch("controlPort"))
    start = mono
    first_cpu = process_usage(pid)
    samples = []
    first_audio = nil
    sampler = Thread.new do
      File.open(pcm, "rb") do |capture|
        last_usage = -1.0
        loop do
          elapsed = mono - start
          if elapsed - last_usage >= 0.5
            samples << process_usage(pid).merge(elapsed: elapsed)
            last_usage = elapsed
          end
          unless first_audio
            bytes = capture.read
            if bytes && !bytes.empty?
              first_audio = raw if bytes.unpack("s<*").any? { |v| v.abs > 1000 }
            end
          end
          sleep 0.02
        end
      end
    end
    last_control = start
    send_lateness = 0.0
    workload[:packets].each_with_index do |packet, index|
      due = start + index * workload[:frames].fdiv(workload[:rate])
      remaining = due - mono
      sleep(remaining) if remaining.positive?
      now = mono
      send_lateness = [send_lateness, now - due].max
      if udp
        sender.send(packet, 0, "127.0.0.1", stream.fetch("dataPort"))
        if now - last_control >= 2
          control_udp.send(anchor_packet, 0, "127.0.0.1", stream.fetch("controlPort"))
          last_control = now
        end
      else
        sender.write(packet)
      end
    end
    send_elapsed = mono - start
    last_cpu = process_usage(pid)
    # Allow all queued audio to reach the monitor before stream teardown.
    sleep 2.2
    sampler.kill
    sampler.join
    checked(control, "POST", "/feedback")
    checked(control, "TEARDOWN", plist: {"streams" => []})
    checked(control, "TEARDOWN", plist: {})
    terminate(recorder)
    recorder = nil
    terminate(pid)
    pid = nil
    audio = analyze_capture(pcm)
    result = {
      implementation: name, codec: mode, duration_seconds: @duration, packets: workload[:packets].size,
      nominal_pcm_seconds: workload[:packets].size * workload[:frames].fdiv(workload[:rate]),
      send_elapsed_seconds: send_elapsed.round(3), maximum_send_late_ms: (send_lateness * 1000).round(2),
      receiver_cpu_seconds: (last_cpu[:cpu] - first_cpu[:cpu]).round(3),
      receiver_single_core_percent: ((last_cpu[:cpu] - first_cpu[:cpu]) * 100 / send_elapsed).round(2),
      mean_rss_kib: (samples.sum { |v| v[:rss] }.fdiv(samples.size)).round,
      peak_rss_kib: samples.map { |v| v[:rss] }.max,
      vmhwm_kib: last_cpu[:hwm],
      first_audio_detected_relative_to_anchor_ms: first_audio && ((first_audio - anchor) / 1_000_000.0).round(2),
      recording_started_relative_to_anchor_ms: ((recording_begin - anchor) / 1_000_000.0).round(2)
    }.merge(audio).merge(playback_statistics(log))
    result.merge!(ruby_mode: @ruby_mode, ruby_version: RUBY_VERSION) if name == "ruby"
    puts JSON.pretty_generate(result)
    result
  rescue Exception => error
    warn "#{label}: #{error.full_message}"
    warn File.read(log).lines.last(60).join if log && File.exist?(log)
    raise
  ensure
    sampler&.kill
    sampler&.join
    event_thread&.kill
    event_thread&.join
    [sender, control_udp, event_socket, socket].compact.each { |io| io.close unless io.closed? }
    terminate(recorder)
    terminate(pid)
  end

  def checked(stream, method, *arguments, **keywords)
    response = request(stream, method, *arguments, **keywords)
    raise "#{method}: #{response[:first]}" unless response[:first].include?(" 200 ")
    response
  end

  def plist(stream, method, body)
    Plist.load(checked(stream, method, plist: body)[:body])
  end

  def wait_until(seconds)
    Timeout.timeout(seconds) do
      sleep 0.02 until yield
    end
  end

  def process_usage(pid)
    stat = File.read("/proc/#{pid}/stat").split(") ", 2).last.split
    status = File.read("/proc/#{pid}/status")
    @ticks ||= Etc.sysconf(Etc::SC_CLK_TCK)
    {cpu: (Integer(stat[11]) + Integer(stat[12])).fdiv(@ticks),
     rss: Integer(status[/^VmRSS:\s+(\d+)/, 1]), hwm: Integer(status[/^VmHWM:\s+(\d+)/, 1])}
  end

  def analyze_capture(path)
    blocks = []
    File.open(path, "rb") do |file|
      while (bytes = file.read(CAPTURE_BLOCK * 4)) && bytes.bytesize == CAPTURE_BLOCK * 4
        samples = bytes.unpack("s<*")
        blocks << Math.sqrt(samples.sum { |value| value * value }.fdiv(samples.size))
      end
    end
    active = blocks.each_index.select { |i| blocks[i] >= 100.0 }
    return {capture_seconds: blocks.size * 0.02, active_seconds: 0.0} if active.empty?
    interval = blocks[active.first..active.last]
    middle = interval[50...-50] || []
    {capture_seconds: (blocks.size * 0.02).round(3),
     active_seconds: (active.size * 0.02).round(3),
     signal_span_seconds: (interval.size * 0.02).round(3),
     interior_near_silent_20ms_blocks: middle.count { |rms| rms < 100 },
     interior_20ms_blocks: middle.size,
     median_signal_block_rms: interval.sort[interval.size / 2].round(2),
     maximum_block_rms: blocks.max.round(2)}
  end

  def playback_statistics(log)
    header = nil
    rows = []
    decisions = drops = resyncs = 0
    File.foreach(log) do |line|
      message = line.sub(/\A\s*[\d.]+\s+"[^"]+"\s+/, "").strip
      if message.start_with?("Av Sync Error")
        header = message.split("|").map(&:strip)
      elsif header && message.match?(/\A-?\d+\.\d+\s/)
        values = message.split
        rows << header.zip(values).to_h if values.size == header.size
      elsif message.start_with?("sync_decision:")
        decisions += 1
        drops += 1 if message.include?("drop_packet=true")
        resyncs += 1 if message.include?("resync_next=true")
      end
    end
    result = {statistics_intervals: rows}
    result.merge!(sync_trace_observations: decisions, sync_trace_dropped_packets: drops,
                  sync_trace_resync_requests: resyncs) if decisions.positive?
    result
  end

  def terminate(pid)
    return unless pid
    Process.kill("TERM", pid)
    Timeout.timeout(5) { Process.wait(pid) }
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  rescue Timeout::Error
    Process.kill("KILL", pid)
    Process.wait(pid)
  end
end

$stdout.sync = true
unless (4..7).cover?(ARGV.size)
  abort "Usage: run-private.sh REFERENCE_BINARY DURATION_SECONDS alac|aac|both OUTPUT_DIRECTORY [native|ruby|both] [VERBOSITY] [interpreter|yjit|zjit]"
end
reference, duration, mode, directory, implementation, verbosity, ruby_mode = ARGV
duration = Float(duration)
implementation ||= "both"
verbosity = Integer(verbosity || 1)
ruby_mode ||= "interpreter"
abort "Expected a positive duration in seconds" unless duration.finite? && duration.positive?
abort "Expected alac, aac or both" unless %w[alac aac both].include?(mode)
abort "Expected native, ruby or both" unless %w[native ruby both].include?(implementation)
abort "Expected verbosity 1 through 3" unless (1..3).cover?(verbosity)
abort "Expected interpreter, yjit or zjit" unless PlaybackBenchmark::RUBY_MODES.key?(ruby_mode)
abort "Reference binary is not executable" if implementation != "ruby" && !File.executable?(reference)
PlaybackBenchmark.new(reference, duration, mode, directory, implementation, verbosity, ruby_mode).run
