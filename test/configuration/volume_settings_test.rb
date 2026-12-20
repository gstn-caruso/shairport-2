require "minitest/autorun"
require "tmpdir"
require "shairport2"

class VolumeSettingsTest < Minitest::Test
  def test_default_volume_and_playback_values
    settings = load("")

    refute settings.volume.ignore_volume_control
    assert_nil settings.volume.maximum_db
    assert_equal 0, settings.volume.range_db
    assert_equal :standard, settings.volume.profile
    refute settings.volume.hardware_priority
    assert_equal(-24.0, settings.volume.default_airplay_volume)
    assert_equal :stereo, settings.playback.mode
  end

  def test_volume_levels_preserve_configured_values_and_integer_conversion
    settings = load('general = { ignore_volume_control = "YES"; volume_max_db = -3.8; default_airplay_volume = -12.5; };')

    assert settings.volume.ignore_volume_control
    assert_equal(-3, settings.volume.maximum_db)
    assert_equal(-12.5, settings.volume.default_airplay_volume)
    assert_equal 0, load('general = { volume_max_db = 0; };').volume.maximum_db
    assert_equal(-2147483648, load('general = { volume_max_db = 1.0e40; };').volume.maximum_db)
  end

  def test_default_airplay_volume_accepts_boundary_values_and_warns_for_out_of_range
    [-30, 0].each do |level|
      assert_equal level.to_f, load("general = { default_airplay_volume = #{level}; };").volume.default_airplay_volume
    end
    settings = load('general = { default_airplay_volume = 1; };')
    assert_equal(-24.0, settings.volume.default_airplay_volume)
    assert_equal [:warning], settings.diagnostics_log.map(&:kind)
    assert_equal 'The default airplay volume setting must be between -30.0 and 0.0.', settings.diagnostics_log.first.message
  end

  def test_invalid_ignore_volume_control_is_rejected
    error = assert_raises(Shairport2::ConfigurationError) { load('general = { ignore_volume_control = "bad"; };') }
    assert_equal 'Invalid ignore_volume_control option choice "bad". It should be "yes" or "no"', error.message
  end

  def test_supported_playback_modes_match_reference_choices
    { "STEREO" => :stereo, "mono" => :mono, "reverse stereo" => :reverse_stereo,
      "both left" => :left_only, "both right" => :right_only }.each do |choice, mode|
      assert_equal mode, load("general = { playback_mode = \"#{choice}\"; };").playback.mode
    end
    error = assert_raises(Shairport2::ConfigurationError) { load('general = { playback_mode = "bad"; };') }
    assert_equal 'Invalid playback_mode choice "bad". It should be "stereo" (default), "mono", "reverse stereo", "both left", "both right"', error.message
  end

  def test_volume_profile_hardware_priority_and_range_preserve_reference_values
    %w[standard FLAT dasl_tapered].each do |choice|
      assert_equal choice.downcase.to_sym, load("general = { volume_control_profile = \"#{choice}\"; };").volume.profile
    end
    settings = load('general = { volume_control_combined_hardware_priority = "yes"; volume_range_db = 40.9; };')
    assert settings.volume.hardware_priority
    assert_equal 40, settings.volume.range_db
    [30, 150].each do |range|
      assert_equal range, load("general = { volume_range_db = #{range}; };").volume.range_db
    end
    [0, 29, 151].each do |range|
      error = assert_raises(Shairport2::ConfigurationError) do
        load("general = { volume_range_db = #{range}; };")
      end
      assert_equal "Invalid volume range  #{range} dB. It should be between 30 and 150 dB. Zero means use the mixer's native range. The setting reamins at 0.", error.message
    end
  end

  def test_invalid_volume_profile_and_priority_are_rejected
    error = assert_raises(Shairport2::ConfigurationError) { load('general = { volume_control_profile = "bad"; };') }
    assert_equal 'Invalid volume_control_profile choice "bad". It should be "standard" (default), "dasl_tapered", or "flat"', error.message
    error = assert_raises(Shairport2::ConfigurationError) { load('general = { volume_control_combined_hardware_priority = "bad"; };') }
    assert_equal 'invalid boolean parameter "general.volume_control_combined_hardware_priority" option choice "bad". It should be "yes" or "no"', error.message
  end

  private

  def load(contents)
    Dir.mktmpdir do |directory|
      path = File.join(directory, "receiver.conf")
      File.write(path, contents)
      options = Shairport2::StartupOptions.parse(["--check-config", "--config", path])
      Shairport2::ConfigurationLoader.load(options, default_path: "unused.conf")
    end
  end
end
