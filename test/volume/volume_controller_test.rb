require "minitest/autorun"
require "shairport2/volume/volume_controller"
require "shairport2/configuration/volume_settings"

class VolumeControllerTest < Minitest::Test
  Volume = Shairport2::Volume
  Level = Volume::AirPlayVolume

  class Hardware
    attr_reader :events
    attr_accessor :mute_succeeds

    def initialize(control, mute_succeeds: true)
      @control = control
      @events = []
      @mute_succeeds = mute_succeeds
    end

    def volume_capabilities
      Volume::OutputVolumeCapabilities.new(range: Volume::VolumeRange.new(-4000, 0), can_set_hardware_volume: true)
    end

    def set_attenuation_cb(value)
      @events << [:gain, value, @control.pcm_snapshot]
    end

    def set_muted(value)
      @events << [:mute, value, @control.pcm_snapshot]
      @mute_succeeds
    end
  end

  class Master
    State = Data.define(:unit_level, :muted)
    attr_reader :state, :events

    def initialize
      @state = State.new(1.0, false)
      @events = []
    end

    def sink_volume
      @state
    end

    def set_sink_volume(unit_level:, muted:)
      @events << [unit_level, muted]
      @state = State.new(muted ? @state.unit_level : unit_level, muted)
    end
  end

  def settings(**overrides)
    Shairport2::VolumeSettings.new(**{
      profile: :flat, maximum_db: nil, range_db: 20, hardware_priority: false,
      ignore_volume_control: false, default_airplay_volume: -24
    }.merge(overrides))
  end

  def test_hardware_muting_gain_and_unmute_follow_reference_order
    shared = Volume::SharedVolumeLevel.new
    control = Volume::VolumeControl.new
    hardware = Hardware.new(control)
    control.apply(Volume::VolumePlan.new(gain_fixed16: 1234), false)
    controller = Volume::VolumeController.new(settings: settings, control: control, shared: shared, hardware: hardware)
    controller.apply(Level.new(-15))
    assert_equal [[:gain, -1000, Volume::PcmVolumeSnapshot.new(1234, false)],
                  [:mute, false, Volume::PcmVolumeSnapshot.new(65_536, false)]], hardware.events
    assert_equal Level.new(-15), shared.current
    hardware.mute_succeeds = false
    controller.apply(Level.new(-144))
    assert_equal [:mute, true, Volume::PcmVolumeSnapshot.new(65_536, false)], hardware.events.last
    assert control.pcm_snapshot.software_muted
  end

  def test_master_volume_synchronization_uses_unity_gain_and_feedback_steps
    shared = Volume::SharedVolumeLevel.new
    control = Volume::VolumeControl.new
    master = Master.new
    controller = Volume::VolumeController.new(settings: settings, control: control, shared: shared, master: master)
    controller.apply(Level.new(-15))
    assert_equal [[0.5, false]], master.events
    assert_equal 65_536, control.pcm_snapshot.gain_fixed16
    assert_equal Level.new(-15), control.remembered_level
    assert_equal Level.new(-15), shared.current
    master.set_sink_volume(unit_level: 0.9, muted: false)
    notifications = []
    controller.synchronize_master_volume(principal: -> { true },
      notification: ->(unit) { notifications << unit; true }, sleeper: ->(_duration) {})
    assert_equal Level.new(-3), shared.current
    assert_in_delta 0.59, notifications.first, 1e-10
    assert_in_delta 0.9, notifications.last, 1e-10
    master.set_sink_volume(unit_level: nil, muted: true)
    controller.synchronize_master_volume(principal: -> { true },
      notification: ->(unit) { notifications << unit; true }, sleeper: ->(_duration) {})
    assert shared.current.mute?
    assert_equal 0.0, notifications.last
  end
  def test_concurrent_setter_mute_is_not_overwritten_by_startup
    shared = Volume::SharedVolumeLevel.new
    control = Volume::VolumeControl.new
    hardware = Hardware.new(control)
    entered = Queue.new
    release = Queue.new
    ordinary_set = hardware.method(:set_attenuation_cb)
    hardware.define_singleton_method(:set_attenuation_cb) do |value|
      ordinary_set.call(value)
      entered << true
      release.pop
    end
    controller = Volume::VolumeController.new(settings: settings, control: control, shared: shared, hardware: hardware)
    startup = Thread.new { controller.apply(Level.new(-15)) }
    entered.pop
    control.remember_level(Level.new(-144))
    started = Queue.new
    setter = Thread.new do
      started << true
      controller.apply(Level.new(-144))
    end
    started.pop
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 1
    until setter.status == "sleep" || !setter.alive?
      flunk "Volume setter did not reach the effect lock" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      Thread.pass
    end
    release << true
    startup.value
    setter.value
    assert_equal [:mute, true], hardware.events.last.first(2)
    assert_equal Level.new(-144), shared.current
    assert_equal Level.new(-144), control.suggested_level(shared)
  ensure
    release << true if startup&.alive?
    startup&.join
    setter&.join
  end

  def test_ignored_control_remembers_shared_without_modifying_muted_pcm
    shared = Volume::SharedVolumeLevel.new
    control = Volume::VolumeControl.new
    control.apply(Volume::VolumePlan.new(request_mute: true), false)
    before = control.pcm_snapshot
    master = Master.new
    controller = Volume::VolumeController.new(settings: settings(ignore_volume_control: true),
      control: control, shared: shared, master: master)
    controller.apply(Level.new(-144), notify_hook: false)
    assert_equal Level.new(-144), shared.current
    assert_equal before, control.pcm_snapshot
    assert_empty master.events
  end

  def test_feedback_stops_if_principal_is_replaced_or_level_changes
    shared = Volume::SharedVolumeLevel.new(Level.new(-30))
    control = Volume::VolumeControl.new
    master = Master.new
    controller = Volume::VolumeController.new(settings: settings, control: control, shared: shared, master: master)
    principal = true
    events = []
    controller.synchronize_master_volume(principal: -> { principal },
      notification: ->(value) { events << value; principal = false; true }, sleeper: ->(_duration) {})
    assert_equal [0.09], events
    assert_equal Level.new(0), shared.current
    controller.synchronize_master_volume(principal: -> { false },
      notification: ->(value) { flunk "notification to replaced session: #{value}" }, sleeper: ->(_duration) {})
  end
end
