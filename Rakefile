require "rake/testtask"

Rake::TestTask.new do |task|
  task.libs << "lib"
  task.pattern = "test/**/*_test.rb"
end

task default: :test

require "open3"
require "shellwords"
require "fileutils"

accessor = "lib/shairport2/native/ffmpeg_accessors.so"
source = "lib/shairport2/native/ffmpeg_accessors.c"

file accessor => [source] do
  flags, errors, status = Open3.capture3("pkg-config", "--cflags", "--libs", "libavcodec", "libavutil", "libswresample")
  abort "FFmpeg development headers and pkg-config are required: #{errors}" unless status.success?

  temporary = "#{accessor}.#{Process.pid}.tmp"
  begin
    sh(*Shellwords.split(ENV.fetch("CC", "cc")), "-Wall", "-Wextra", "-Werror", "-shared", "-fPIC", source,
       "-o", temporary, *Shellwords.split(flags))
    File.rename(temporary, accessor)
  ensure
    FileUtils.rm_f(temporary)
  end
end

desc "Build the receiver's FFmpeg native accessors against installed headers"
task native: accessor
