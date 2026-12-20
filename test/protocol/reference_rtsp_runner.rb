# Run the wire comparison sequentially against native and Ruby receivers in an
# isolated network/mount namespace with a private Avahi system bus and /dev/shm.
# Usage: bundle exec ruby -Ilib test/protocol/reference_rtsp_runner.rb REFERENCE_BINARY
require "rbconfig"
require "socket"
require "timeout"
require "tmpdir"
require "open3"
require_relative "../audio/pulse_test_support"
require_relative "reference_rtsp_check"
require "shairport2/timing/shared_clock_memory"

class ReferenceRtspRunner
  def initialize(reference)
    @root = File.expand_path("../..", __dir__)
    @reference = File.expand_path(reference)
  end

  def run
    raise "A private Avahi D-Bus address is required" unless ENV["DBUS_SYSTEM_BUS_ADDRESS"]
    raise "Private PipeWire test tools required" unless PulseTestSupport.available?

    clock = Shairport2::Timing::SharedClockMemory.create
    PulseTestSupport.with_private_server do |environment|
      Dir.mktmpdir("shairport-rtsp-diff-") do |directory|
        ports = Array.new(2) { TCPServer.open("127.0.0.1", 0) { |listener| listener.local_address.ip_port } }
        check = ReferenceRtspCheck.new(*ports)
        commands = [[@reference], [RbConfig.ruby, File.join(@root, "bin/shairport-2")]]
        snapshots = commands.zip(ports).map do |command, port|
          with_receiver(command, port, environment, directory) { check.exercise(port) }
        end
        check.compare(*snapshots)
      end
    end
  ensure
    clock&.close
  end

  private

  def with_receiver(command, port, environment, directory)
    config = File.join(directory, "receiver.conf")
    File.write(config, <<~CONF)
      general = { name = "Reference Test"; port = #{port}; airplay_device_id = 0x001122334455L; };
      pulseaudio = { server = "#{environment.fetch('PULSE_SERVER')}"; sink = "shairport_test"; sync_master_volume = "no"; };
      diagnostics = { log_verbosity = 1; };
    CONF
    log = File.join(directory, "#{port}.log")
    pid = Process.spawn(environment, *command, "--config", config, out: log, err: [:child, :out], chdir: @root)
    wait_until(pid, log, 15) do
      TCPSocket.open("127.0.0.1", port, &:close)
      true
    rescue Errno::ECONNREFUSED
      false
    end
    wait_until(pid, log, 10) do
      published, _, status = Open3.capture3("avahi-browse", "-rtp", "_airplay._tcp")
      status.success? && published.include?(";#{port};")
    end
    yield
  rescue Exception
    warn File.read(log).lines.last(60).join if log && File.exist?(log)
    raise
  ensure
    terminate(pid)
  end

  def wait_until(pid, log, timeout)
    Timeout.timeout(timeout) do
      until yield
        raise "Receiver exited early: #{File.read(log)}" if Process.waitpid(pid, Process::WNOHANG)
        sleep(0.1)
      end
    end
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

ReferenceRtspRunner.new(ARGV.fetch(0)).run
