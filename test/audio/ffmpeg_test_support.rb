require "fileutils"
require "json"
require "open3"
require "shellwords"
require "tmpdir"

module FFmpegTestSupport
  def self.compile_accessors
    directory = Dir.mktmpdir("shairport-ffmpeg-")
    cleanup = -> { FileUtils.remove_entry(directory) }
    if defined?(Minitest) && Minitest.respond_to?(:after_run)
      Minitest.after_run(&cleanup)
    else
      at_exit(&cleanup)
    end

    source = File.expand_path("../../lib/shairport2/native/ffmpeg_accessors.c", __dir__)
    library = File.join(directory, "ffmpeg_accessors.so")
    flags = command("pkg-config", "--cflags", "--libs", "libavcodec", "libavutil", "libswresample")
    command(ENV.fetch("CC", "cc"), "-Wall", "-Wextra", "-Werror", "-shared", "-fPIC",
            source, "-o", library, *Shellwords.split(flags))
    library
  end

  def self.command(*args, input: "")
    output, errors, status = Open3.capture3(*args, stdin_data: input, binmode: true)
    raise "#{args.first} failed: #{errors}" unless status.success?
    output
  end

  def self.alac_packet(sample_rate:, channels:, sample_bits: 16)
    Dir.mktmpdir("shairport-alac-") do |directory|
      path = File.join(directory, "audio.m4a")
      interleaved = channels.transpose.flatten.pack(sample_bits == 16 ? "s<*" : "l<*")
      command("ffmpeg", "-v", "error", "-f", sample_bits == 16 ? "s16le" : "s32le", "-ar", sample_rate.to_s,
              "-ac", channels.size.to_s, "-i", "pipe:0", "-c:a", "alac", "-bits_per_raw_sample", sample_bits.to_s, path,
              input: interleaved)
      metadata = command("ffprobe", "-v", "error", "-show_packets", "-of", "json", path)
      packet = JSON.parse(metadata).fetch("packets").fetch(0)
      File.binread(path, Integer(packet.fetch("size")), Integer(packet.fetch("pos")))
    end
  end

  def self.aac_stream(sample_rate:, channels:)
    # AirPlay reconstructs channel configuration 7 for eight-channel packets.
    # FFmpeg 8.0.1's 7.1 encoder produces that format; newer FFmpeg encoders
    # choose a configuration > 7 or a PCE instead. Preserve a synthetic stream
    # generated with FFmpeg 8.0.1, the sine samples below, and layout 7.1.
    if channels == 8 && sample_rate == 48_000
      return File.binread(File.join(__dir__, "fixtures", "aac_48000_8ch.adts"))
    end

    samples = Array.new(2048) do |frame|
      Array.new(channels) { |channel| (Math.sin(frame * (channel + 1) * 0.021) * 10_000).to_i }
    end
    layout = {2 => "stereo", 6 => "5.1"}.fetch(channels)
    command("ffmpeg", "-v", "error", "-f", "s16le", "-ar", sample_rate.to_s,
            "-ac", channels.to_s, "-channel_layout", layout, "-i", "pipe:0",
            "-c:a", "aac", "-f", "adts", "pipe:1", input: samples.flatten.pack("s<*"))
  end

  def self.adts_packets(bytes)
    packets = []
    offset = 0
    while offset < bytes.bytesize
      size = ((bytes.getbyte(offset + 3) & 3) << 11) |
             (bytes.getbyte(offset + 4) << 3) | (bytes.getbyte(offset + 5) >> 5)
      packets << bytes.byteslice(offset, size)
      offset += size
    end
    packets
  end
end
