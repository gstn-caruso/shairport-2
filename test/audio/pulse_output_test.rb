require "minitest/autorun"
require "shairport2/audio/pulse_output"

class PulseOutputTest < Minitest::Test
  def test_failure_to_connect_releases_resources
    error = assert_raises(Shairport2::Audio::AudioError) do
      Shairport2::Audio::PulseOutput.new(server: "unix:/nonexistent/shairport2-pulse-test", timeout: 0.25)
    end
    assert_equal :pulse_connection_failed, error.kind
    assert_operator error.native_code, :>, 0
    refute_empty Shairport2::Native::PulseAudio.pa_strerror(error.native_code)
  end
end
