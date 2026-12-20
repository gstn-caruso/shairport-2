require "tmpdir"
require "open3"
require "timeout"
require "fileutils"

module PulseTestSupport
  PROGRAMS = %w[pipewire pipewire-pulse wireplumber pactl].freeze

  def self.available?
    pulse = ENV["SHAIRPORT2_TEST_PULSEAUDIO"]
    programs = pulse ? [pulse, "pactl", "parec", "paplay"] : PROGRAMS
    programs.all? do |program|
      if program.include?(File::SEPARATOR)
        File.executable?(program)
      else
        ENV.fetch("PATH").split(File::PATH_SEPARATOR).any? do |directory|
          File.executable?(File.join(directory, program))
        end
      end
    end
  end

  def self.with_private_server
    Dir.mktmpdir("shairport-pulse-") do |directory|
      environment = {
        "XDG_RUNTIME_DIR" => directory, "PIPEWIRE_RUNTIME_DIR" => directory,
        "PIPEWIRE_REMOTE" => "pipewire-0",
        "PULSE_RUNTIME_PATH" => File.join(directory, "pulse"),
        "PULSE_STATE_PATH" => File.join(directory, "state"),
        "PULSE_SERVER" => "unix:#{directory}/pulse/native",
        "XDG_CONFIG_HOME" => File.join(directory, "config"),
        "XDG_STATE_HOME" => File.join(directory, "state"),
        "XDG_CACHE_HOME" => File.join(directory, "cache"),
        "DBUS_SESSION_BUS_ADDRESS" => "unix:path=#{directory}/no-bus"
      }
      processes = []
      begin
        if (pulse = ENV["SHAIRPORT2_TEST_PULSEAUDIO"])
          start_pulseaudio(pulse, environment, directory, processes)
        else
          start_pipewire(environment, directory, processes)
        end
        wait_until { pactl(environment, "list", "short", "sinks").include?("shairport_test") }
        yield environment
      ensure
        processes.reverse_each do |pid|
          begin
            Process.kill("TERM", pid)
            Timeout.timeout(3) { Process.wait(pid) }
          rescue Timeout::Error
            Process.kill("KILL", pid)
            Process.wait(pid)
          rescue Errno::ESRCH, Errno::ECHILD
            # A child that exited early cannot hold a test resource.
          end
        end
      end
    end
  end

  def self.start_pipewire(environment, directory, processes)
    processes << spawn_server(environment, directory, "pipewire")
    wait_until { File.socket?(File.join(directory, "pipewire-0")) }
    # Policy only: do not enumerate ALSA, Bluetooth or camera hardware.
    processes << spawn_server(environment, directory, "wireplumber", "-p", "policy")
    processes << spawn_server(environment, directory, "pipewire-pulse")
    wait_until { File.socket?(File.join(directory, "pulse", "native")) }
    pactl(environment, "load-module", "module-null-sink", "sink_name=shairport_test")
  end

  def self.start_pulseaudio(pulse, environment, directory, processes)
    socket = File.join(environment.fetch("PULSE_RUNTIME_PATH"), "native")
    FileUtils.mkdir_p(File.dirname(socket))
    # Load only an isolated null sink and its private client socket. An idle
    # null sink can otherwise delay the first timing update.
    arguments = ["-n", "--daemonize=no", "--use-pid-file=no", "--exit-idle-time=-1", "--high-priority=no",
                 "--realtime=no", "--log-target=stderr", "-L", "module-null-sink sink_name=shairport_test rate=48000 channels=2",
                 "-L", "module-native-protocol-unix socket=#{socket} auth-anonymous=1"]
    processes << spawn_server(environment, directory, pulse, *arguments)
    wait_until { File.socket?(socket) }
    wait_until { pactl(environment, "list", "short", "sinks").include?("shairport_test") }
    # Keep the null sink clock running at a short requested latency. Wait for
    # actual monitor bytes rather than relying on its asynchronous RUNNING state.
    processes << Process.spawn(environment, "paplay", "--raw", "--device=shairport_test", "--format=s16le",
                               "--rate=48000", "--channels=2", "--latency-msec=20", "/dev/zero", out: File::NULL, err: File::NULL)
    warmup = File.join(directory, "warmup.pcm")
    processes << Process.spawn(environment, "parec", "--raw", "--device=shairport_test.monitor", "--format=s16le",
                               "--rate=48000", "--channels=2", "--latency-msec=20", out: warmup, err: File::NULL)
    wait_until { File.exist?(warmup) && File.size(warmup) > 4800 }
  end

  def self.spawn_server(environment, directory, name, *arguments)
    Process.spawn(environment, name, *arguments, out: File.join(directory, "#{File.basename(name)}.log"), err: [:child, :out])
  end

  def self.pactl(environment, *arguments)
    output, status = Open3.capture2e(environment, "pactl", *arguments)
    raise "Private pactl #{arguments.join(' ')} failed: #{output}" unless status.success?

    output
  end

  def self.wait_until(timeout: 5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until (value = yield)
      raise "Timed out waiting for the private PulseAudio server" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

      sleep(0.01)
    end
    value
  end
end
