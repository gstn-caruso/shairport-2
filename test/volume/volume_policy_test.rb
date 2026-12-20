require "minitest/autorun"
require "shairport2/volume/volume_policy"
require "shairport2/configuration/volume_settings"

class VolumePolicyTest < Minitest::Test
  Volume = Shairport2::Volume

  def volume_settings(**overrides)
    Shairport2::VolumeSettings.new(**{
      profile: :standard, maximum_db: nil, range_db: 0, hardware_priority: true,
      ignore_volume_control: false, default_airplay_volume: -24
    }.merge(overrides))
  end

  def plan(level, settings: volume_settings, output: Volume::OutputVolumeCapabilities.new)
    Volume::VolumePolicy.plan(Volume::AirPlayVolume.new(level), settings, output)
  end

  def test_profiles_preserve_attenuation_and_gain
    { standard: -1800, flat: -3000, dasl_tapered: -1000 }.each do |profile, expected|
      settings = volume_settings(profile: profile, range_db: 60)
      decision = plan(-15, settings: settings)
      assert_in_delta expected, decision.software_attenuation_cb, 1e-9
      assert_equal (65_536 * 10**(decision.software_attenuation_cb / 2000.0)).to_i, decision.gain_fixed16
      assert_equal 0, plan(0, settings: settings).software_attenuation_cb
      [-30, 1, -31].each { |level| assert_equal(-6000, plan(level, settings: settings).software_attenuation_cb) }
    end
  end

  def test_wire_parameter_rounding_mute_and_slider
    assert_equal(-15.123456954956055, Volume::AirPlayVolume.from_wire_parameter("-15.1234567").value)
    assert_equal 0, Volume::AirPlayVolume.from_wire_parameter("not-a-number").value
    assert_equal(-12.5, Volume::AirPlayVolume.from_wire_parameter("  -12.5remaining").value)
    assert_equal(-12.0, Volume::AirPlayVolume.from_wire_parameter("-12\0ignored").value)
    assert Volume::AirPlayVolume.new(-144).mute?
    refute Volume::AirPlayVolume.new(-144.000001).mute?
    refute Volume::AirPlayVolume.new(Float::NAN).playable?
    assert_equal 0.5, Volume::AirPlayVolume.new(-15).unit_level
    assert_equal Volume::AirPlayVolume.new(-15), Volume::AirPlayVolume.from_unit_level(0.5)
  end
  def hardware(minimum = -4000, setter: true)
    Volume::OutputVolumeCapabilities.new(range: Volume::VolumeRange.new(minimum, 0), can_set_hardware_volume: setter)
  end

  def test_nonfinite_and_near_mute_levels_attenuate_without_mute
    [Float::NAN, Float::INFINITY, -Float::INFINITY, -144.000001].each do |level|
      decision = plan(level)
      assert_equal(-9630, decision.software_attenuation_cb)
      assert_equal 1, decision.gain_fixed16
      refute decision.request_mute
      assert decision.unmute
    end
  end

  def test_fractional_limits_and_integer_half_slope
    assert_in_delta(-1200.2, plan(-15, output: hardware(-4001)).hardware_attenuation_cb, 1e-9)
    settings = volume_settings(maximum_db: -6.75, range_db: 20.009)
    assert_equal(-600, plan(0, settings: settings).software_attenuation_cb)
    assert_equal(-2600, plan(-30, settings: settings).software_attenuation_cb)
    decision = plan(0, settings: volume_settings(maximum_db: -6.75), output: hardware)
    assert_equal(-600, decision.hardware_attenuation_cb)
    assert_equal 65_536, decision.gain_fixed16
    refute decision.maximum_ignored
  end

  def test_maximum_outside_hardware_range
    settings = volume_settings(maximum_db: -50)
    decision = plan(0, settings: settings, output: hardware)
    assert decision.maximum_ignored
    assert_equal 0, decision.hardware_attenuation_cb
    assert_equal 65_536, decision.gain_fixed16
    muted = plan(-144, settings: settings, output: hardware)
    assert muted.maximum_ignored
    assert muted.request_mute
    assert_nil muted.hardware_attenuation_cb
    assert_nil muted.gain_fixed16
    refute muted.unmute
    settings = volume_settings(maximum_db: -50, range_db: 60, profile: :flat)
    decision = plan(-15, settings: settings, output: hardware)
    assert_equal(-4000, decision.hardware_attenuation_cb)
    assert_equal(-4000, decision.software_attenuation_cb)
    assert_equal 3000, decision.scaled_attenuation_cb
    refute decision.maximum_ignored
    refute decision.range_ignored
  end

  def test_oversized_software_and_mixed_ranges
    settings = volume_settings(range_db: 100)
    decision = plan(-30, settings: settings)
    assert decision.range_ignored
    assert_equal(-9630, decision.software_attenuation_cb)
    settings = volume_settings(range_db: 200, profile: :flat)
    decision = plan(-15, settings: settings, output: hardware)
    assert decision.range_ignored
    assert_equal 6815, decision.scaled_attenuation_cb
    assert_equal(-4000, decision.hardware_attenuation_cb)
    assert_equal(-2815, decision.software_attenuation_cb)
  end

  def test_hardware_capability_requires_range_and_setter
    decision = plan(-15, output: hardware(-4000, setter: false))
    assert_nil decision.hardware_attenuation_cb
    assert_nil decision.gain_fixed16
    assert_equal 0, decision.software_attenuation_cb
    assert decision.unmute
    decision = plan(-15, settings: volume_settings(profile: :flat),
                    output: Volume::OutputVolumeCapabilities.new(can_set_hardware_volume: true))
    assert_nil decision.hardware_attenuation_cb
    assert_equal(-4815, decision.software_attenuation_cb)
  end

  def test_attenuation_priority_and_hardware_only_unity
    settings = volume_settings(range_db: 60, profile: :flat)
    decision = plan(-15, settings: settings, output: hardware)
    assert_equal(-3000, decision.hardware_attenuation_cb)
    assert_equal 0, decision.software_attenuation_cb
    decision = plan(-15, settings: settings.with(hardware_priority: false), output: hardware)
    assert_equal(-1000, decision.hardware_attenuation_cb)
    assert_equal(-2000, decision.software_attenuation_cb)
    decision = plan(-15, settings: settings.with(range_db: 20, hardware_priority: false), output: hardware)
    assert_equal(-1000, decision.hardware_attenuation_cb)
    assert_equal 65_536, decision.gain_fixed16
  end

  def test_ignored_control_does_not_mute_or_change_gain
    settings = volume_settings(range_db: 20, profile: :flat, ignore_volume_control: true)
    decision = plan(-144, settings: settings, output: hardware)
    refute decision.request_mute
    refute decision.unmute
    assert_nil decision.gain_fixed16
    assert_equal 0, plan(-15, settings: settings, output: hardware).hardware_attenuation_cb
  end
  def test_master_sync_strict_wire_parameter_accepts_only_complete_valid_levels
    level = Volume::AirPlayVolume
    assert_equal level.new(-144), level.from_strict_wire_parameter(" -144\t\r\n")
    assert_equal(-15.123456954956055, level.from_strict_wire_parameter("-15.1234567").value)
    assert_equal level.new(-15), level.from_strict_wire_parameter("-0x1.ep+3")
    assert_equal level.new(-12), level.from_strict_wire_parameter("-12\0ignored")
    ["", " ", "nan", "inf", "not-a-number", "-12.5remaining", "-30.1", "1", "-144.001"].each do |value|
      assert_nil level.from_strict_wire_parameter(value)
    end
  end
end
