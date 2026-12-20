require "minitest/autorun"
require "tmpdir"
require "shairport2"

class ChannelSettingsTest < Minitest::Test
  def test_default_surround_mixdown_and_mapping_settings
    channels = load("").channels

    assert_equal 0x60f, channels.six_channel_layout_mask
    assert_equal 0x63f, channels.eight_channel_layout_mask
    assert channels.mixdown_enabled
    assert_equal 0, channels.mixdown_layout_mask
    assert channels.output_channel_mapping_enabled
    assert_empty channels.output_channel_map
  end

  def test_surround_choices_accept_native_layouts_or_explicit_disabling
    channels = load('general = { six_channel_mode = "5.1"; eight_channel_mode = "7.1(wide)"; };').channels
    assert_equal 0x3f, channels.six_channel_layout_mask
    assert_equal 0xff, channels.eight_channel_layout_mask

    channels = load('general = { six_channel_mode = "off"; eight_channel_mode = "NO"; };').channels
    assert_equal 0, channels.six_channel_layout_mask
    assert_equal 0, channels.eight_channel_layout_mask
    channels = load('general = { six_channel_mode = "YES"; eight_channel_mode = "on"; };').channels
    assert_equal 0x60f, channels.six_channel_layout_mask
    assert_equal 0x63f, channels.eight_channel_layout_mask
  end

  def test_invalid_surround_layouts_retain_reference_defaults_with_warnings
    settings = load('general = { eight_channel_mode = "unknown-layout"; six_channel_mode = "stereo"; };')
    assert_equal 0x60f, settings.channels.six_channel_layout_mask
    assert_equal 0x63f, settings.channels.eight_channel_layout_mask
    assert_equal [
      'the eight_channel_mode setting "unknown-layout" is not recognised -- it should be "off" or "on" or an eight-channel FFmpeg channel layout, e.g. "7.1". eight_channel_mode is set to "off".',
      'the six_channel_mode setting "stereo" is a 2-channel layout. If a channel layout is given, it must be a 6-channel layout. six_channel_mode is set to "off".'
    ], settings.diagnostics_log.map(&:message)
  end

  def test_mixdown_can_be_disabled_or_set_to_a_native_layout
    settings = load('diagnostics = { log_verbosity = 1; }; general = { mixdown = "off"; };')
    refute settings.channels.mixdown_enabled
    assert_equal 0, settings.channels.mixdown_layout_mask
    assert_equal ['mixdown disabled.'], settings.diagnostics_log.map(&:message)
    settings = load('general = { mixdown = "stereo"; };')
    assert settings.channels.mixdown_enabled
    assert_equal 3, settings.channels.mixdown_layout_mask
    settings = load('general = { mixdown = "unknown"; };')
    assert settings.channels.mixdown_enabled
    assert_equal 0, settings.channels.mixdown_layout_mask
    assert_equal ['the mixdown setting "unknown" is not recognised -- it should be "off" or "auto" or an FFmpeg channel layout, e.g. "stereo". the mixdown is set to "auto".'], settings.diagnostics_log.map(&:message)
  end

  def test_output_mapping_preserves_order_and_replaces_unknown_names_with_silence
    settings = load('general = { output_channel_mapping = ("FR", "--", "FL", "unknown", "BFR"); };')
    assert settings.channels.output_channel_mapping_enabled
    assert_equal %w[FR -- FL -- --], settings.channels.output_channel_map
    assert_equal [
      'during channel mapping, "unknown" was not recognised as a channel name -- as a result, output channel 3 will be silent.',
      'during channel mapping, "BFR" was not recognised as a channel name -- as a result, output channel 4 will be silent.'
    ], settings.diagnostics_log.map(&:message)
    channels = load('general = { output_channel_mapping = "off"; };').channels
    refute channels.output_channel_mapping_enabled
    assert_empty channels.output_channel_map
    channels = load('general = { output_channel_mapping = "auto"; };').channels
    assert channels.output_channel_mapping_enabled
    assert_empty channels.output_channel_map
  end

  def test_invalid_or_empty_mapping_warns_and_oversized_mapping_is_rejected
    settings = load('general = { output_channel_mapping = (); };')
    assert settings.channels.output_channel_mapping_enabled
    assert_empty settings.channels.output_channel_map
    assert_equal ['the output_channel_mapping setting was empty. No output channel mapping will be done.'], settings.diagnostics_log.map(&:message)
    settings = load('general = { output_channel_mapping = "invalid"; };')
    assert settings.channels.output_channel_mapping_enabled
    assert_equal ['the output_channel_mapping setting "invalid" is not recognised -- it should be "auto", "off" or a bracketed comma-separated list of short channel names, e.g. ("FL", "FR", "LFE");'], settings.diagnostics_log.map(&:message)
    error = assert_raises(Shairport2::ConfigurationError) do
      load('general = { output_channel_mapping = ("FL", "FR", "FL", "FR", "FL", "FR", "FL", "FR", "FL"); };')
    end
    assert_equal 'general.output_channel_mapping supports at most eight channels', error.message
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
