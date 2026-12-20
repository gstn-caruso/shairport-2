require "minitest/autorun"
require "stringio"
require "tmpdir"
require "shairport2"

class ReceiverCommandTest < Minitest::Test
  def test_version_is_reported_without_constructing_runtime_environment
    environment = ->(_options) { flunk "version must not collect configuration environment" }
    command, stdout, stderr = command(environment: environment)

    assert_equal 0, command.run(["--version"])
    assert_equal "7.1.0-AirPlay2-smi10-OpenSSL-Avahi-PulseAudio-sysconfdir:/etc\n", stdout.string
    assert_empty stderr.string
  end

  def test_invalid_arguments_report_usage_error_before_any_configuration_access
    environment = ->(_options) { flunk "invalid arguments must not collect configuration environment" }
    command, stdout, stderr = command(environment: environment)

    assert_equal 2, command.run(["--config"])
    assert_empty stdout.string
    assert_equal "--config requires a file path\n", stderr.string
  end

  def test_configuration_check_prints_warning_and_does_not_start_services
    Dir.mktmpdir do |directory|
      path = File.join(directory, "receiver.conf")
      File.write(path, 'general = { name = ""; port = 7100; };')
      command, stdout, stderr = command(default_path: path)

      assert_equal 0, command.run(["--check-config"])
      assert_empty stdout.string
      assert_equal "The \"general.name\" parameter is an empty string and has been ignored.\n", stderr.string
    end
  end

  def test_configuration_error_returns_one_and_prints_diagnostics_in_order
    Dir.mktmpdir do |directory|
      path = File.join(directory, "receiver.conf")
      File.write(path, 'general = { name = ""; port = -1; };')
      command, stdout, stderr = command()

      assert_equal 1, command.run(["--check-config", "--config", path])
      assert_empty stdout.string
      assert_equal "The \"general.name\" parameter is an empty string and has been ignored.\n" \
                   "Invalid port number  \"-1\". It should be between 0 and 65535, default is 7000\n", stderr.string
    end
  end

  def test_receive_passes_effective_settings_to_runtime_and_returns_its_status
    Dir.mktmpdir do |directory|
      path = File.join(directory, "receiver.conf")
      File.write(path, 'general = { port = 7100; };')
      received = []
      environment = ->(options) do
        assert_equal :receive, options.operation
        Shairport2::ConfigurationEnvironment.new(hostname: "receiver.local")
      end
      application = ->(settings) { received << settings; 7 }
      command, stdout, stderr = command(default_path: path, environment: environment, application: application)

      assert_equal 7, command.run([])
      assert_equal 1, received.size
      assert_equal 7100, received.first.network.port
      assert_equal "Receiver", received.first.network.service_name
      assert_empty stdout.string
      assert_empty stderr.string
    end
  end

  private

  def command(environment: ->(_options) { Shairport2::ConfigurationEnvironment.new }, application: ->(_settings) { flunk "unexpected startup" }, default_path: "/unused.conf")
    version = Shairport2::ProgramVersion.new(package_version: "7.1.0", sysconfdir: "/etc")
    stdout = StringIO.new
    stderr = StringIO.new
    command = Shairport2::ReceiverCommand.new(version: version, default_path: default_path, environment: environment,
                                              application: application, stdout: stdout, stderr: stderr)
    [command, stdout, stderr]
  end
end
