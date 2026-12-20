require "minitest/autorun"
require "tmpdir"
require "shairport2"

class ConfigurationFileTest < Minitest::Test
  def setup
    @directory = Dir.mktmpdir
    @path = File.join(@directory, "receiver.conf")
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_empty_file_has_no_settings
    configuration = load("")

    assert_equal @path, configuration.path
    assert_equal File.realpath(@path), configuration.real_path
    assert_empty configuration.settings
  end

  def test_groups_and_strings_survive_native_tree_cleanup
    configuration = load('general = { name = "Living Room"; };')
    File.unlink(@path)

    general = configuration.settings.fetch("general")
    assert_equal :group, general.type
    name = general.value.fetch("name")
    assert_equal :string, name.type
    assert_equal "Living Room", name.value
  end

  def test_scalar_types_retain_libconfig_numeric_widths_and_booleans
    configuration = load(<<~CONF)
      general = { port = 7100; device = 0x112233445566L; small_long = 2L; gain = -3.8; enabled = true; disabled = false; };
    CONF

    values = configuration.settings.fetch("general").value
    assert_equal Shairport2::ConfigurationSetting.new(type: :int, value: 7100), values.fetch("port")
    assert_equal Shairport2::ConfigurationSetting.new(type: :int64, value: 0x112233445566), values.fetch("device")
    assert_equal Shairport2::ConfigurationSetting.new(type: :int64, value: 2), values.fetch("small_long")
    assert_equal Shairport2::ConfigurationSetting.new(type: :float, value: -3.8), values.fetch("gain")
    assert_equal Shairport2::ConfigurationSetting.new(type: :bool, value: true), values.fetch("enabled")
    assert_equal Shairport2::ConfigurationSetting.new(type: :bool, value: false), values.fetch("disabled")
  end

  def test_array_and_list_types_and_element_order_are_preserved
    configuration = load('rates = [44100, 48000]; mixed = ("FL", 2L, { enabled = true; });')

    rates = configuration.settings.fetch("rates")
    assert_equal :array, rates.type
    assert_equal [:int, :int], rates.value.map(&:type)
    assert_equal [44100, 48000], rates.value.map(&:value)
    mixed = configuration.settings.fetch("mixed")
    assert_equal :list, mixed.type
    assert_equal [:string, :int64, :group], mixed.value.map(&:type)
    assert_equal "FL", mixed.value[0].value
    assert_equal 2, mixed.value[1].value
    assert_equal true, mixed.value[2].value.fetch("enabled").value
  end

  def test_missing_default_configuration_has_no_settings_or_real_path
    configuration = Shairport2::ConfigurationFile.load(
      Shairport2::StartupOptions.parse([]), default_path: @path
    )

    assert_equal @path, configuration.path
    assert_nil configuration.real_path
    assert_empty configuration.settings
  end

  def test_missing_explicit_configuration_is_rejected
    error = assert_raises(Shairport2::ConfigurationError) do
      Shairport2::ConfigurationFile.load(
        Shairport2::StartupOptions.parse(["--config", @path]), default_path: "unused.conf"
      )
    end

    assert_equal "Unable to read configuration #{@path}: No such file or directory", error.message
  end

  def test_malformed_configuration_reports_line_and_file_and_does_not_poison_later_reads
    first = load('general = { name = "First"; };')
    error = assert_raises(Shairport2::ConfigurationError) do
      load("general = {\n  port = ;\n};\n")
    end
    last = load("")

    assert_equal "Line 2 of the configuration file \"#{File.realpath(@path)}\":\nsyntax error", error.message
    assert_equal "First", first.settings.fetch("general").value.fetch("name").value
    assert_empty last.settings
  end

  def test_unreadable_explicit_and_default_files_are_rejected
    File.write(@path, 'general = { port = 7100; };')
    File.chmod(0o000, @path)
    skip "File permissions do not restrict the current user" if File.readable_real?(@path)

    explicit = Shairport2::StartupOptions.parse(["--config", @path])
    error = assert_raises(Shairport2::ConfigurationError) do
      Shairport2::ConfigurationFile.load(explicit, default_path: "unused.conf")
    end
    assert_equal "Unable to read configuration #{@path}: Permission denied", error.message

    defaults = Shairport2::StartupOptions.parse([])
    error = assert_raises(Shairport2::ConfigurationError) do
      Shairport2::ConfigurationFile.load(defaults, default_path: @path)
    end
    assert_equal "Error reading configuration file \"#{File.realpath(@path)}\": \"file I/O error\".", error.message
  end

  def test_default_configuration_uses_the_resolved_symlink_target
    File.write(@path, 'general = { name = "Receiver"; };')
    link = File.join(@directory, "default.conf")
    File.symlink(@path, link)

    configuration = Shairport2::ConfigurationFile.load(
      Shairport2::StartupOptions.parse(["--check-config"]), default_path: link
    )

    assert_equal link, configuration.path
    assert_equal File.realpath(@path), configuration.real_path
    assert_equal "Receiver", configuration.settings.fetch("general").value.fetch("name").value
  end

  def test_directory_is_rejected_as_configuration_file
    error = assert_raises(Shairport2::ConfigurationError) do
      Shairport2::ConfigurationFile.load(
        Shairport2::StartupOptions.parse(["--config", @directory]), default_path: "unused.conf"
      )
    end

    assert_equal "Error reading configuration file \"#{File.realpath(@directory)}\": \"file I/O error\".", error.message
  end

  def test_unresolvable_nonmissing_default_path_is_rejected
    File.write(@path, "")
    nested = File.join(@path, "nested.conf")

    error = assert_raises(Shairport2::ConfigurationError) do
      Shairport2::ConfigurationFile.load(
        Shairport2::StartupOptions.parse([]), default_path: nested
      )
    end

    assert_equal "Unable to read configuration #{nested}: Not a directory", error.message
  end

  def test_native_grammar_preserves_includes_comments_and_concatenated_strings
    included = File.join(@directory, "included.conf")
    File.write(included, <<~CONF)
      # Included settings
      general = { name = "Living" " Room"; /* comment */ port = 0x1BBC; };
    CONF

    configuration = load(<<~CONF)
      @include "#{included}"
      // Other settings
      pulseaudio = { server = "unix:/test"; };
    CONF

    general = configuration.settings.fetch("general").value
    assert_equal "Living Room", general.fetch("name").value
    assert_equal 7100, general.fetch("port").value
    assert_equal "unix:/test", configuration.settings.fetch("pulseaudio").value.fetch("server").value
  end

  def test_malformed_include_reports_the_included_file
    included = File.join(@directory, "included.conf")
    File.write(included, "general = {\n  port = ;\n};\n")

    error = assert_raises(Shairport2::ConfigurationError) do
      load("@include \"#{included}\"\n")
    end

    assert_equal "Line 2 of the configuration file \"#{included}\":\nsyntax error", error.message
  end

  def test_sample_configuration_is_readable
    sample = File.expand_path("../../scripts/shairport-2.conf", __dir__)
    configuration = Shairport2::ConfigurationFile.load(
      Shairport2::StartupOptions.parse(["--config", sample]), default_path: "unused.conf"
    )

    assert_equal "%H", configuration.settings.fetch("general").value.fetch("name").value
    assert_equal 60, configuration.settings.fetch("sessioncontrol").value.fetch("session_timeout").value
  end

  private

  def load(contents)
    File.write(@path, contents)
    Shairport2::ConfigurationFile.load(
      Shairport2::StartupOptions.parse(["--config", @path]), default_path: "unused.conf"
    )
  end
end
