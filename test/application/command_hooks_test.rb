require "minitest/autorun"
require "tmpdir"
require "rbconfig"
require "json"
require "shairport2"

class CommandHooksTest < Minitest::Test
  def test_blocking_hooks_execute_arguments_directly_and_append_volume_and_error_values
    Dir.mktmpdir do |directory|
      script = File.join(directory, "write log.rb")
      File.write(script, 'require "json"; File.write(ARGV.shift, JSON.generate(ARGV))')
      volume_log = File.join(directory, "volume.json")
      error_log = File.join(directory, "error.json")
      volume = "#{RbConfig.ruby} \"#{script}\" \"#{volume_log}\" 'quoted argument'"
      unfixable = "#{RbConfig.ruby} \"#{script}\" \"#{error_log}\""
      hooks = Shairport2::CommandHooks.new(settings(volume_change: volume, unfixable_error: unfixable, wait_for_completion: true))

      hooks.volume_changed(-12.5)
      hooks.unfixable_error("output_device_stalled")

      assert_equal ["quoted argument", "-12.500000"], JSON.parse(File.read(volume_log))
      assert_equal ["output_device_stalled"], JSON.parse(File.read(error_log))
    end
  end

  def test_before_play_captures_output_when_requested_without_waiting_for_explicit_blocking
    Dir.mktmpdir do |directory|
      script = File.join(directory, "output.rb")
      File.write(script, 'STDOUT.write("audio-device\n")')
      hooks = Shairport2::CommandHooks.new(settings(before_play: "#{RbConfig.ruby} #{script}", start_returns_output: true))

      assert_equal "audio-device", hooks.before_play
      File.write(script, 'STDOUT.write("x" * 100_000)')
      assert_equal "x" * 255, hooks.before_play
    end
  end

  def test_missing_commands_and_execution_failure_do_not_interrupt_receiver
    warnings = []
    hooks = Shairport2::CommandHooks.new(settings(after_play: "/missing-command"), warning: ->(message) { warnings << message })

    assert_nil hooks.before_play
    assert_nil hooks.after_play
    assert_equal 1, warnings.size
    assert_match(/failed to start/, warnings.first)
  end

  def test_cancelled_volume_wait_releases_the_session_and_reaps_the_child
    Dir.mktmpdir do |directory|
      script = File.join(directory, "wait.rb")
      ready = File.join(directory, "ready")
      release = File.join(directory, "release")
      File.write(script, <<~RUBY)
        File.write(ARGV[0], Process.pid)
        sleep(0.005) until File.exist?(ARGV[1])
      RUBY
      hooks = Shairport2::CommandHooks.new(settings(volume_change: "#{RbConfig.ruby} #{script} #{ready} #{release}",
                                                      wait_for_completion: true))
      cancelled = false
      scoped = hooks.for_session(cancelled: -> { cancelled })
      worker = Thread.new { scoped.volume_changed(-15) }
      begin
        assert wait_until { File.exist?(ready) && !File.empty?(ready) }, "Command did not start"
        pid = Integer(File.read(ready))
        assert worker.alive?
        cancelled = true
        assert worker.join(1), "Cancellation did not release the blocking hook"
        File.write(release, "")
        assert wait_until { !process_alive?(pid) }, "Child was not reaped after cancellation"
      ensure
        File.write(release, "")
        worker.join(2)
      end
    end
  end

  def test_cancelled_before_play_capture_does_not_wait_for_pipe_eof
    Dir.mktmpdir do |directory|
      script = File.join(directory, "capture.rb")
      ready = File.join(directory, "ready")
      release = File.join(directory, "release")
      File.write(script, <<~RUBY)
        STDOUT.write("partial")
        STDOUT.flush
        File.write(ARGV[0], Process.pid)
        sleep(0.005) until File.exist?(ARGV[1])
      RUBY
      hooks = Shairport2::CommandHooks.new(settings(before_play: "#{RbConfig.ruby} #{script} #{ready} #{release}",
                                                      start_returns_output: true))
      cancelled = false
      worker = Thread.new { hooks.for_session(cancelled: -> { cancelled }).before_play }
      begin
        assert wait_until { File.exist?(ready) && !File.empty?(ready) }, "Command did not start"
        pid = Integer(File.read(ready))
        cancelled = true
        assert worker.join(1), "Cancellation did not release the output capture"
        assert_nil worker.value
        File.write(release, "")
        assert wait_until { !process_alive?(pid) }, "Child was not reaped after cancellation"
      ensure
        File.write(release, "")
        worker.join(2)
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

  def process_alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end

  def settings(**changes)
    Shairport2::SessionHooks.new(before_play: nil, after_play: nil, before_active: nil, after_active: nil,
                                 volume_change: nil, unfixable_error: nil, wait_for_completion: false,
                                 start_returns_output: false).with(**changes)
  end
end
