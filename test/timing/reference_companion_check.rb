# Run against a built C++ reference: bundle exec ruby -Ilib test/timing/reference_companion_check.rb build/cmake-4.2
require "open3"
require "securerandom"
require "tmpdir"
require "shairport2/timing/companion_clock"
require "shairport2/timing/companion_runtime"
require "shairport2/timing/companion_application"
require "shairport2/timing/receiver_clock_source"

module ReferenceCompanionCheck
  Timing = Shairport2::Timing
  MASK64 = (1 << 64) - 1

  def self.follow(origin, correction = 0)
    packet = "\0".b * 44
    packet[0, 4] = [0x18, 2, packet.size].pack("CCn")
    packet[8, 8] = [(correction * 65536) & MASK64].pack("Q>")
    seconds, nanos = origin.divmod(1_000_000_000)
    packet[34, 10] = [seconds >> 32, seconds & 0xffffffff, nanos].pack("nNN")
    packet
  end

  def self.check_handlers(binary)
    observed = Timing::ClockSample.new(0, 0, 0, 0)
    state = nil
    operations = 0
    Open3.popen3(binary, "handlers") do |input, output, errors, wait|
      verify = lambda do |command|
        input.puts(command)
        reference = output.gets&.split&.map { |value| Integer(value) }
        raise "Divergence at #{command}: expected #{reference.inspect}, Ruby #{observed.deconstruct.inspect}" unless reference == observed.deconstruct

        operations += 1
      end
      reset = lambda do
        observed = Timing::ClockSample.new(0, 0, 0, 0)
        state = Timing::CompanionClock.new(name: "/nqptp", publish: ->(sample) { observed = sample }, awaken: ->(*_) {})
        verify.call("reset")
      end
      control = lambda do |time, command|
        state.control("/nqptp #{command}\0", time)
        verify.call("C #{time} #{command}")
      end
      packet = lambda do |time, peer, bytes|
        state.receive(bytes, peer, time)
        verify.call("P #{time} #{peer} #{bytes.unpack1('H*')}")
      end
      random = Random.new(512)
      5.times do |scenario|
        reset.call
        time = 1_000_000_000
        peer = "127.0.0.2"
        id = 42
        control.call(time, "T #{peer} 127.0.0.3")
        control.call(time, "B")
        packet.call(time, peer, Timing::PtpPacket.awakening_announcement(id, 248, 248))
        base_offset = scenario.even? ? 9_000_000_000 : -(time / 2)
        500.times do |index|
          time += random.rand(100_000_000..150_000_000)
          case index % 100
          when 10
            control.call(time, "T #{peer} 127.0.0.9")
          when 20
            control.call(time, "P")
          when 30
            control.call(time, "E")
          when 35
            control.call(time, "B")
          when 50
            control.call(time, "T invalid")
          when 60
            id += 1
            packet.call(time, peer, Timing::PtpPacket.awakening_announcement(id, 248, 248))
          when 70
            control.call(time, "E")
          when 93
            control.call(time, "T #{peer}")
            control.call(time, "B")
            packet.call(time, peer, Timing::PtpPacket.awakening_announcement(id, 248, 248))
          end
          origin = time + base_offset + random.rand(-10_000_000..10_000_000)
          packet.call(time, peer, follow(origin, random.rand(-2000..2000)))
        end
        control.call(time, "T")
      end
      input.close
      raise errors.read unless wait.value.success?
    end
    puts "#{operations} deterministic C++/Ruby clock snapshots matched"
  end

  def self.wait_for(source)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    loop do
      reading = source.read
      return reading if yield(reading)
      raise "Timed out waiting for NQPTP publication" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.005
    end
  end

  def self.check_reference_runtime(binary)
    name = "/shairport2-reference-ruby-#{Process.pid}-#{SecureRandom.hex(8)}"
    Open3.popen3(binary, name) do |input, output, errors, wait|
      begin
        input.close
        raise "Reference startup timed out" unless IO.select([output], nil, nil, 5)

        _event, general, control = output.gets.split.map(&:to_i)
        source = Timing::ReceiverClockSource.new(name: name, control_host: "127.0.0.2", control_port: control)
        source.start
        raise "Expected no master on startup" unless source.read.status == :clock_no_master

        UDPSocket.open do |socket|
          socket.bind("127.0.0.3", general)
          source.send_control("T 127.0.0.3")
          source.send_control("B")
          sleep 0.05 # The companion's control socket is polled independently from PTP.
          socket.send(Timing::PtpPacket.awakening_announcement(42, 248, 248), 0, "127.0.0.2", general)
          await_wakeup(socket)
          origin = Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond) + 9_000_000_000
          socket.send(follow(origin), 0, "127.0.0.2", general)
          sample = wait_for(source) { |reading| reading.status == :clock_ok }.sample
          raise "Clock sample did not preserve the sender time" unless sample.master_clock_id == 42 &&
            (sample.local_time + sample.local_to_master_time_offset) & MASK64 == origin

          source.send_control("T")
          wait_for(source) { |reading| reading.status == :clock_no_master }
        end
      ensure
        source&.close
        Process.kill("TERM", wait.pid)
      end
      raise errors.read unless wait.value.success?
    end
    raise "Reference failed to remove shared memory" if File.exist?("/dev/shm#{name}")

    puts "Ruby receiver clock source interoperated with the actual C++ companion UDP runtime and SMI10 mapping"
  end

  def self.check_ruby_runtime(binary)
    name = "/shairport2-ruby-reference-#{Process.pid}-#{SecureRandom.hex(8)}"
    time = 1_000_000_000
    runtime = Timing::CompanionRuntime.new(name: name, ptp_address: "127.0.0.2", control_address: "127.0.0.2",
      event_port: 0, general_port: 0, control_port: 0, clock: -> { time }, sleep_for: ->(_) {})
    client = Timing::ControlClient.new(name: name, host: "127.0.0.2", port: runtime.control_port)
    Open3.popen3(binary, name) do |input, output, errors, wait|
      raise "Reference receiver could not map SMI10" unless Integer(output.gets) == 10

      verify = lambda do |expected|
        input.puts("read")
        actual = output.gets.split.map(&:to_i)
        raise "C++ receiver read #{actual.inspect}, expected #{expected.inspect}" unless actual == expected
      end
      verify.call([5, 0, 0, 0, 0]) # clock_no_master
      client.send_message("T 127.0.0.3")
      runtime.poll_once(50)
      client.send_message("B")
      runtime.poll_once(50)
      UDPSocket.open do |socket|
        socket.bind("127.0.0.3", runtime.general_port)
        socket.send(Timing::PtpPacket.awakening_announcement(42, 248, 248), 0, "127.0.0.2", runtime.general_port)
        runtime.poll_once(50)
        socket.send(follow(10_000_000_000), 0, "127.0.0.2", runtime.general_port)
        runtime.poll_once(50)
        verify.call([1, 42, time, 9_000_000_000, time]) # clock_ok
        client.send_message("E")
        runtime.poll_once(50)
        time += 125_000_000
        socket.send(follow(10_125_000_000), 0, "127.0.0.2", runtime.general_port)
        runtime.poll_once(50)
        verify.call([5, 0, 0, 0, 0])
      end
      input.close
      raise errors.read unless wait.value.success?
    end
    puts "Actual C++ receiver ptp_get_clock_info interoperated with the Ruby companion UDP runtime and SMI10 mapping"
  ensure
    runtime&.close
  end

  def self.measure_latency(label, name, ports, count: 200)
    _, general, control = ports
    source = Timing::ReceiverClockSource.new(name: name, control_host: "127.0.0.2", control_port: control)
    source.start
    latencies = []
    UDPSocket.open do |socket|
      socket.bind("127.0.0.3", general)
      source.send_control("T 127.0.0.3")
      source.send_control("B")
      sleep 0.05
      socket.send(Timing::PtpPacket.awakening_announcement(42, 248, 248), 0, "127.0.0.2", general)
      await_wakeup(socket)
      last_sample_time = 0
      (count + 10).times do |index|
        packet = follow(Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond) + 9_000_000_000)
        sent_at = Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW, :nanosecond)
        socket.send(packet, 0, "127.0.0.2", general)
        reading = wait_for(source) { |value| value.status == :clock_ok && value.sample.local_time != last_sample_time }
        last_sample_time = reading.sample.local_time
        latencies << (last_sample_time - sent_at) / 1000.0 if index >= 10
        sleep 0.01
      end
    end
    latencies.sort!
    percentiles = [0.5, 0.95, 0.99].map { |p| latencies[(latencies.size * p).ceil - 1] }
    puts format("%s raw-clock loopback send-to-capture (us; %d samples): p50 %.1f, p95 %.1f, p99 %.1f, max %.1f",
                label, count, *percentiles, latencies.last)
  ensure
    source&.close
  end

  def self.await_wakeup(socket)
    2.times do
      raise "Wakeup announcement timed out" unless IO.select([socket], nil, nil, 5)

      socket.recv(64)
    end
  end

  def self.benchmark(binary)
    name = "/shairport2-benchmark-cpp-#{Process.pid}-#{SecureRandom.hex(8)}"
    Open3.popen3(binary, name) do |input, output, errors, wait|
      begin
        input.close
        raise "Reference startup timed out" unless IO.select([output], nil, nil, 5)

        measure_latency("C++", name, output.gets.split.map(&:to_i))
      ensure
        Process.kill("TERM", wait.pid)
      end
      raise errors.read unless wait.value.success?
    end
    name = "/shairport2-benchmark-ruby-#{Process.pid}-#{SecureRandom.hex(8)}"
    read, write = IO.pipe
    pid = fork do
      read.close
      factory = lambda do |logger|
        runtime = Timing::CompanionRuntime.new(name: name, ptp_address: "127.0.0.2", control_address: "127.0.0.2",
          event_port: 0, general_port: 0, control_port: 0, logger: logger)
        write.puts([runtime.event_port, runtime.general_port, runtime.control_port].join(" "))
        write.close
        runtime
      end
      exit! Timing::CompanionApplication.new(version: "benchmark", runtime: factory).run([])
    end
    write.close
    raise "Ruby startup timed out" unless IO.select([read], nil, nil, 5)

    measure_latency("Ruby", name, read.gets.split.map(&:to_i))
  ensure
    read&.close
    if pid
      Process.kill("TERM", pid)
      _, status = Process.waitpid2(pid)
      raise "Ruby benchmark companion failed" unless status.success?
    end
  end
end

build = ARGV.fetch(0)
Dir.mktmpdir do |directory|
  binary = File.join(directory, "reference-nqptp-peer")
  source = File.join(__dir__, "fixtures/reference_nqptp_peer.cpp")
  library = File.join(build, "companion/nqptp/libnqptp-core.a")
  command = [ENV.fetch("CXX", "c++"), "-std=c++20", "-Icompanion/nqptp", "-Isrc/timing", source, library, "-pthread", "-lrt", "-o", binary]
  abort "Unable to build reference NQPTP fixture" unless system(*command)

  ReferenceCompanionCheck.check_handlers(binary)
  ReferenceCompanionCheck.check_reference_runtime(binary)

  receiver = File.join(directory, "reference-receiver-clock")
  source = File.join(__dir__, "fixtures/reference_receiver_clock.cpp")
  object = File.join(build, "CMakeFiles/receiver.dir/src/timing/ptp-utilities.cpp.o")
  command = [ENV.fetch("CXX", "c++"), "-std=c++20", "-I#{build}", "-Isrc", "-I.", source, object, "-pthread", "-o", receiver]
  abort "Unable to build reference receiver fixture" unless system(*command)

  ReferenceCompanionCheck.check_ruby_runtime(receiver)
  ReferenceCompanionCheck.benchmark(binary) if ARGV.include?("--benchmark")
end
