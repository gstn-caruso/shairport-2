require "minitest/autorun"
require "shairport2/audio/output_selector"
require "shairport2/configuration/output_capabilities"
require "shairport2/configuration/volume_settings"

class OutputSelectorTest < Minitest::Test
  Audio = Shairport2::Audio

  def settings(ignore: false, maximum: nil)
    Shairport2::VolumeSettings.new(ignore_volume_control: ignore, maximum_db: maximum, range_db: 0,
                                  profile: :standard, hardware_priority: false, default_airplay_volume: -24)
  end

  def selector(formats: %i[s16_le s32_le], rates: [44_100, 48_000], channels: [2], volume: settings, mode: :stereo)
    capabilities = Shairport2::OutputCapabilities.new(formats: formats, sample_rates: rates, channel_counts: channels)
    Audio::OutputSelector.new(capabilities: capabilities, volume_settings: volume, playback_mode: mode)
  end

  def test_exact_rate_matches_deepest_pcm_unless_processing_disabled
    input = Audio::AudioFormat.from_ssrc(0x0000face)
    assert_equal Audio::SelectedOutput.new(44_100, 2, :s32_le), selector.choose(input) { true }
    assert_equal Audio::SelectedOutput.new(44_100, 2, :s16_le),
                 selector(volume: settings(ignore: true)).choose(input) { true }
    assert_equal Audio::SelectedOutput.new(44_100, 2, :s32_le),
                 selector(volume: settings(ignore: true), mode: :mono).choose(input) { true }
  end

  def test_rate_multiples_and_channels_are_prioritized
    input = Audio::AudioFormat.from_ssrc(0x17000000)
    chosen = selector(rates: [44_100, 96_000], channels: [2, 6]).choose(input) { true }
    assert_equal Audio::SelectedOutput.new(96_000, 2, :s32_le), chosen
    surround = Audio::AudioFormat.from_ssrc(0x27000000)
    chosen = selector(rates: [48_000], channels: [2, 8]).choose(surround) { true }
    assert_equal Audio::SelectedOutput.new(48_000, 8, :s32_le), chosen
  end

  def test_backend_rejection_searches_alternative_formats
    input = Audio::AudioFormat.from_ssrc(0x17000000)
    assert_equal Audio::SelectedOutput.new(48_000, 2, :s16_le),
                 selector.choose(input) { |candidate| candidate.sample_format == :s16_le }
    assert_nil selector.choose(input) { false }
  end
  def test_odd_supported_rate_preserves_packed_reference_rate
    input = Audio::AudioFormat.from_ssrc(0x17000000)
    probes = []
    selected = selector(rates: [11_025]).choose(input) do |candidate|
      probes << candidate.sample_rate
      true
    end
    assert_equal [11_025], probes
    assert_equal 11_024, selected.sample_rate
  end
end
