require "minitest/autorun"
require_relative "ffmpeg_test_support"
require "shairport2/native/pulse_audio"

class PulseAudioAbiTest < Minitest::Test
  Native = Shairport2::Native::PulseAudio

  def test_bound_structure_layouts_and_constants_match_installed_headers
    structure_fields = {
      "pa_sample_spec" => [Native::SampleSpec, %i[format rate channels], true],
      "pa_channel_map" => [Native::ChannelMap, %i[channels map], true],
      "pa_cvolume" => [Native::Volume, %i[channels values], true],
      "pa_buffer_attr" => [Native::BufferAttributes, %i[maxlength tlength prebuf minreq fragsize], true],
      "pa_sink_info" => [Native::SinkInfo, %i[name index sample_spec channel_map owner_module volume mute], false],
      "pa_server_info" => [Native::ServerInfo, %i[sample_spec default_sink_name], false]
    }
    constants = {
      "PA_VOLUME_NORM" => Native::VOLUME_NORM,
      "PA_INVALID_INDEX" => Native::INVALID_INDEX,
      "PA_CHANNELS_MAX" => Native::CHANNELS_MAX,
      "PA_CONTEXT_READY" => Native::CONTEXT_READY,
      "PA_STREAM_READY" => Native::STREAM_READY,
      "PA_OPERATION_RUNNING" => Native::OPERATION_RUNNING,
      "PA_OPERATION_DONE" => Native::OPERATION_DONE,
      "PA_STREAM_START_CORKED" => Native::START_CORKED,
      "PA_STREAM_INTERPOLATE_TIMING" => Native::INTERPOLATE_TIMING,
      "PA_STREAM_NOT_MONOTONIC" => Native::NOT_MONOTONIC,
      "PA_STREAM_AUTO_TIMING_UPDATE" => Native::AUTO_TIMING_UPDATE,
      "PA_STREAM_ADJUST_LATENCY" => Native::ADJUST_LATENCY,
      "PA_STREAM_START_UNMUTED" => Native::START_UNMUTED,
      "PA_STREAM_RELATIVE_VOLUME" => Native::RELATIVE_VOLUME
    }
    expressions = {}
    structure_fields.each do |name, (ruby_struct, fields, measure_size)|
      expressions["sizeof(#{name})"] = ruby_struct.size if measure_size
      fields.each { |field| expressions["offsetof(#{name}, #{field})"] = ruby_struct.offset_of(field) }
    end
    expressions.merge!(constants)
    source = <<~C
      #include <stddef.h>
      #include <stdio.h>
      #include <pulse/pulseaudio.h>
      int main(void) {
        #{expressions.keys.map { |expr| "printf(\"%llu\\n\", (unsigned long long)(#{expr}));" }.join("\n")}
      }
    C
    Dir.mktmpdir("shairport-pulse-abi-") do |directory|
      output = File.join(directory, "probe")
      FFmpegTestSupport.command(ENV.fetch("CC", "cc"), "-x", "c", "-", "-o", output, input: source)
      actual = FFmpegTestSupport.command(output).lines.map { |line| Integer(line) }
      assert_equal expressions.values, actual
    end
  end
end
