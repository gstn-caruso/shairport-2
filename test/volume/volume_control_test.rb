require "minitest/autorun"
require "shairport2/volume/volume_control"

class VolumeControlTest < Minitest::Test
  Volume = Shairport2::Volume
  Level = Volume::AirPlayVolume

  def test_unremembered_controls_follow_shared_level_until_session_override
    shared = Volume::SharedVolumeLevel.new(Level.new(-24))
    first = Volume::VolumeControl.new
    second = Volume::VolumeControl.new
    assert_equal Level.new(-24), first.suggested_level(shared)
    shared.remember(Level.new(-15))
    assert_equal Level.new(-15), first.suggested_level(shared)
    assert_equal Level.new(-15), second.suggested_level(shared)
    first.remember_level(Level.new(-30))
    shared.remember(Level.new(0))
    assert_equal Level.new(-30), first.suggested_level(shared)
    assert_equal Level.new(0), second.suggested_level(shared)
  end

  def test_pcm_snapshot_preserves_gain_and_software_mute
    control = Volume::VolumeControl.new
    control.apply(Volume::VolumePlan.new(gain_fixed16: 1234, unmute: true), false)
    control.apply(Volume::VolumePlan.new(request_mute: true), false)
    control.apply(Volume::VolumePlan.new, false)
    assert_equal Volume::PcmVolumeSnapshot.new(1234, true), control.pcm_snapshot
    control.apply(Volume::VolumePlan.new(gain_fixed16: 65_536, unmute: true), false)
    control.apply(Volume::VolumePlan.new(request_mute: true), true)
    assert_equal Volume::PcmVolumeSnapshot.new(65_536, false), control.pcm_snapshot
  end

  def test_gain_and_mute_snapshots_are_atomic
    control = Volume::VolumeControl.new
    setter = Thread.new do
      1000.times do
        control.apply(Volume::VolumePlan.new(gain_fixed16: 11, request_mute: true), false)
        control.apply(Volume::VolumePlan.new(gain_fixed16: 22, unmute: true), false)
        Thread.pass
      end
    end
    allowed = [[65_536, false], [11, true], [22, false]]
    1000.times do
      snapshot = control.pcm_snapshot
      assert_includes allowed, [snapshot.gain_fixed16, snapshot.software_muted]
      Thread.pass
    end
  ensure
    setter&.join
  end
end
