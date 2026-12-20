require "minitest/autorun"
require_relative "ffmpeg_test_support"
ENV["SHAIRPORT2_FFMPEG_ACCESSORS"] ||= FFmpegTestSupport.compile_accessors
require "shairport2/audio/playback_worker"
require "shairport2/configuration/configuration_loader"
require "shairport2/application/startup_options"
require "shairport2/monitoring/playback_statistics"
require "shairport2/monitoring/statistics_formatter"

class PlaybackWorkerTest < Minitest::Test
  Audio = Shairport2::Audio
  Timing = Shairport2::Timing
  Monitoring = Shairport2::Monitoring

  class Output
    def supports_output?(candidate) = candidate.sample_format == :s32_le

    def configure(**settings)
      @frame_bytes = settings.fetch(:channels) * 4
      %w[FL FR]
    end

    def play(bytes) = bytes.bytesize / @frame_bytes
    def poll; end
    def flush; end

    def latency_frames
      raise Audio::AudioError.new(:output_device_stalled)
    end
  end

  class Clock
    def ready? = true
    def frame_at(_time) = nil
    def now = 0
    def schedule(_timestamp) = 1_000_000_000
  end

  class ResyncOutput < Output
    attr_accessor :latency_frames
    attr_reader :writes

    def initialize
      @latency_frames = 0
      @writes = []
    end

    def play(bytes)
      super.tap { |frames| @writes << frames }
    end
  end

  class ResyncClock < Clock
    def now = 1_000_000_000

    def schedule(timestamp)
      return now - 100_000_000 if timestamp > 2**31
      return now + 20_000_000 if timestamp == 100
      return now + 200_000_000 if timestamp >= 100 + 41 * 352

      now + 100_000_000
    end
  end

  def test_resync_accounts_for_audio_already_queued_before_adding_silence
    settings = Shairport2::ConfigurationLoader.load(Shairport2::StartupOptions.parse([]),
      default_path: "/nonexistent/shairport2-worker-test")
    settings = settings.with(diagnostics: settings.diagnostics.with(verbosity: 3))
    output = ResyncOutput.new
    pipeline = Audio::AudioPipeline.new(settings: settings, output: output, volume: Shairport2::Volume::VolumeControl.new)
    format = Audio::AudioFormat.from_ssrc(0x0000face)
    pipeline.prepare_decoder(format)
    frame = Audio::DecodedAudioFrame.new(352, 44_100, 2, :s16p, ["\0" * 704, "\0" * 704])
    buffer = Audio::AudioPacketBuffer.new
    42.times do |index|
      packet = Audio::QueuedAudioPacket.new(format: format, sequence: index + 1, timestamp: 100 + index * 352,
                                             timestamp_gap: 0, frame: frame)
      buffer.accept(index + 1, now: 0) { packet }
    end
    resync_requested = false
    worker = Audio::PlaybackWorker.new(settings: settings, buffer: buffer, pipeline: pipeline, output: output,
      clock: ResyncClock.new, timing: Timing::PlaybackTiming.new, running: -> { true }, enabled: -> { true },
      statistics: Monitoring::PlaybackStatistics.new,
      formatter: Monitoring::StatisticsFormatter.new(stream: :realtime, has_delay: true, has_backend_stats: false,
                                                      debug_enabled: false),
      connection_id: 1, stream_type: :realtime,
      diagnostic: ->(kind, detail) { resync_requested = detail.resync_next if kind == :sync_decision })
    41.times { assert worker.step }
    assert resync_requested

    output.latency_frames = 8000
    output.writes.clear
    worker.step
    assert_equal 820, output.writes.first
  ensure
    pipeline&.close
  end

  def test_explicit_output_stall_reports_once_during_preroll
    settings = Shairport2::ConfigurationLoader.load(Shairport2::StartupOptions.parse([]),
      default_path: "/nonexistent/shairport2-worker-test")
    output = Output.new
    pipeline = Audio::AudioPipeline.new(settings: settings, output: output, volume: Shairport2::Volume::VolumeControl.new)
    format = Audio::AudioFormat.from_ssrc(0x0000face)
    pipeline.prepare_decoder(format)
    frame = Audio::DecodedAudioFrame.new(352, 44_100, 2, :s16p, ["\0" * 704, "\0" * 704])
    packet = Audio::QueuedAudioPacket.new(format: format, sequence: 1, timestamp: 100, timestamp_gap: 0, frame: frame)
    buffer = Audio::AudioPacketBuffer.new
    buffer.accept(1, now: 0) { packet }
    diagnostics = []
    worker = Audio::PlaybackWorker.new(settings: settings, buffer: buffer, pipeline: pipeline, output: output,
      clock: Clock.new, timing: Timing::PlaybackTiming.new, running: -> { true }, enabled: -> { true },
      statistics: Monitoring::PlaybackStatistics.new,
      formatter: Monitoring::StatisticsFormatter.new(stream: :realtime, has_delay: true, has_backend_stats: false,
                                                      debug_enabled: false),
      connection_id: 1, stream_type: :realtime,
      diagnostic: ->(kind, detail) { diagnostics << [kind, detail] if kind == :unfixable_error })
    4.times { worker.step }
    assert_equal [[:unfixable_error, [:output_device_stalled, :preroll]]], diagnostics
  ensure
    pipeline&.close
  end
end
