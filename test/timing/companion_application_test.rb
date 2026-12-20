require "minitest/autorun"
require "open3"
require "securerandom"
require "socket"
require "shairport2/timing/companion_application"

class CompanionApplicationTest < Minitest::Test
  Timing = Shairport2::Timing

  def test_cli_reports_release_identity_and_help_without_opening_endpoints
    version = File.read("VERSION").strip
    output, error, status = Open3.capture3(RbConfig.ruby, "bin/shairport-2-nqptp", "--version")
    assert status.success?, error
    assert_equal "shairport-2-nqptp #{version}; NQPTP 1.2.8; Shared Memory Interface smi10\n", output
    output, error, status = Open3.capture3(RbConfig.ruby, "bin/shairport-2-nqptp", "-h")
    assert status.success?, error
    assert_equal Timing::CompanionApplication::HELP, output
    output, error, status = Open3.capture3(RbConfig.ruby, "bin/shairport-2-nqptp", "--unknown")
    assert_equal 1, status.exitstatus
    assert_empty output
    assert_equal "Unknown argument: --unknown\n", error
  end

  def test_signal_termination_releases_isolated_memory_and_sockets
    name = "/shairport2-signal-#{Process.pid}-#{SecureRandom.hex(8)}"
    rd, wr = IO.pipe
    pid = fork do
      rd.close
      factory = lambda do |logger|
        runtime = Timing::CompanionRuntime.new(name: name, ptp_address: "127.0.0.2", control_address: "127.0.0.2",
          event_port: 0, general_port: 0, control_port: 0, logger: logger)
        wr.puts([runtime.event_port, runtime.general_port, runtime.control_port].join(" "))
        wr.close
        runtime
      end
      app = Timing::CompanionApplication.new(version: "test", runtime: factory, realtime: -> {})
      exit! app.run([])
    end
    wr.close
    assert IO.select([rd], nil, nil, 5), "companion did not start"
    ports = rd.gets.split.map(&:to_i)
    assert_equal 3, ports.size
    reader = Timing::SharedClockMemory.open(name: name)
    assert_equal :clock_no_master, reader.read.status
    Process.kill("TERM", pid)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 3
    loop do
      result = Process.waitpid2(pid, Process::WNOHANG)
      if result
        pid = nil
        assert result[1].success?
        break
      end
      flunk "companion did not terminate" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      sleep 0.01
    end
    assert_raises(Errno::ENOENT) { Timing::SharedClockMemory.open(name: name) }
    ports.each { |port| UDPSocket.open { |socket| socket.bind("127.0.0.2", port) } }
  ensure
    reader&.close
    rd&.close unless rd&.closed?
    wr&.close unless wr&.closed?
    if pid
      Process.kill("KILL", pid) rescue nil
      Process.wait(pid) rescue nil
    end
  end
end
