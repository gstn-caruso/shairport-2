require "minitest/autorun"
require "shairport2/audio/channel_mapping"

class ChannelMappingTest < Minitest::Test
  ChannelMapping = Shairport2::Audio::ChannelMapping

  def test_signed_front_mono_mixes_before_summing
    mapping = ChannelMapping.new(%w[FL FR], 4, enabled: true, names: %w[FR FM -- FL])
    assert_equal [9, 6, 0, 5, -9, -6, 0, -5, 9, 2, 0, -5],
                 mapping.map([5, 9, -5, -9, -5, 9])
    refute mapping.incomplete?
  end
  def test_disabled_mapping_ignores_names
    mapping = ChannelMapping.new(%w[FL FR], 2, names: %w[FR FL], device_names: "UNKNOWN")
    assert_equal [5, 9], mapping.map([5, 9])
    refute mapping.incomplete?
  end

  def test_repeated_names_and_unassigned_fallback
    mapping = ChannelMapping.new(%w[FL FR FC], 4, enabled: true, names: %w[FR FR])
    assert_equal [9, 9, 5, 13], mapping.map([5, 9, 13])
  end

  def test_device_names_and_unknown_channel
    mapping = ChannelMapping.new(%w[FL FR], 2, enabled: true, device_names: "UNKNOWN FL")
    assert_equal [9, 5], mapping.map([5, 9])
    assert mapping.incomplete?
    assert_raises(Shairport2::Audio::AudioError) { mapping.map([5]) }
  end

  def test_unassigned_output_channels_are_silent
    mapping = ChannelMapping.new(%w[FL FR], 4)
    assert_equal [5, 9, 0, 0], mapping.map([5, 9])
  end
end
