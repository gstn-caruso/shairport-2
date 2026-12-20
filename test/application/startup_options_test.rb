require "minitest/autorun"
require "shairport2"

class StartupOptionsTest < Minitest::Test
  def test_no_arguments_starts_with_default_configuration
    options = Shairport2::StartupOptions.parse([])

    assert_equal :receive, options.operation
    assert_nil options.configuration_path
  end

  def test_explicit_configuration_path_is_owned_without_changing_it
    path = +"/tmp/receiver settings.conf"
    arguments = ["--config", path]

    options = Shairport2::StartupOptions.parse(arguments)
    assert_equal ["--config", "/tmp/receiver settings.conf"], arguments
    path.replace("other.conf")

    assert_equal :receive, options.operation
    assert_equal "/tmp/receiver settings.conf", options.configuration_path
    assert options.configuration_path.frozen?
  end

  def test_version_does_not_require_configuration
    options = Shairport2::StartupOptions.parse(["--version"])

    assert_equal :version, options.operation
    assert_nil options.configuration_path
  end

  def test_check_uses_default_configuration_when_no_path_is_given
    options = Shairport2::StartupOptions.parse(["--check-config"])

    assert_equal :check_configuration, options.operation
    assert_nil options.configuration_path
  end

  def test_check_accepts_configuration_before_or_after_operation
    [
      ["--check-config", "--config", "receiver.conf"],
      ["--config", "receiver.conf", "--check-config"]
    ].each do |arguments|
      options = Shairport2::StartupOptions.parse(arguments)

      assert_equal :check_configuration, options.operation
      assert_equal "receiver.conf", options.configuration_path
    end
  end

  def test_configuration_option_requires_a_path
    [["--config"], ["--config", ""], ["--config", "--version"]].each do |arguments|
      error = assert_raises(ArgumentError, arguments.inspect) do
        Shairport2::StartupOptions.parse(arguments)
      end

      assert_equal "--config requires a file path", error.message
    end
  end

  def test_repeated_configuration_path_is_rejected
    error = assert_raises(ArgumentError) do
      Shairport2::StartupOptions.parse(["--config", "a", "--config", "b"])
    end

    assert_equal "Invalid or repeated argument: --config", error.message
  end

  def test_repeated_check_operation_is_rejected
    error = assert_raises(ArgumentError) do
      Shairport2::StartupOptions.parse(["--check-config", "--check-config"])
    end

    assert_equal "Invalid or repeated argument: --check-config", error.message
  end

  def test_version_is_a_standalone_operation
    [
      ["--version", "--version"],
      ["--version", "--check-config"],
      ["--version", "--config", "a"],
      ["--config", "a", "--version"],
      ["--version", "unexpected"]
    ].each do |arguments|
      error = assert_raises(ArgumentError, arguments.inspect) do
        Shairport2::StartupOptions.parse(arguments)
      end

      assert_equal "Invalid or repeated argument: --version", error.message
    end
  end

  def test_removed_and_unrecognized_arguments_are_rejected
    [
      ["receiver.conf"], ["-c", "receiver.conf"], ["-V"], ["--daemon"],
      ["-v"], ["--", "pulse"], ["--unknown"], ["--help"], ["--config=a.conf"]
    ].each do |arguments|
      error = assert_raises(ArgumentError, arguments.inspect) do
        Shairport2::StartupOptions.parse(arguments)
      end

      assert_equal "Invalid or repeated argument: #{arguments.first}", error.message
    end
  end

  def test_configuration_path_may_start_with_a_single_hyphen
    options = Shairport2::StartupOptions.parse(["--config", "-receiver.conf"])

    assert_equal "-receiver.conf", options.configuration_path
  end
end
