# Optional timing microbenchmark, run with:
#   bundle exec ruby -Ilib test/performance/timing_benchmark.rb [iterations]
# Use an alternate -I path to compare the same workload against a baseline.

require "securerandom"
require "shairport2/timing/companion_clock"
require "shairport2/timing/rtp_arithmetic"
require "shairport2/timing/shared_clock_memory"

module TimingBenchmark
  Timing = Shairport2::Timing
  MASK64 = (1 << 64) - 1
  START = 1_000_000_000_000_000

  def self.run(count)
    puts "#{RUBY_DESCRIPTION}; #{count} iterations per primary workload"
    packets = follow_packets(count)
    2.times do
      clock = Timing::CompanionClock.new(name: "/perf", publish: ->(_) {}, awaken: ->(*_) {})
      clock.control("/perf T 127.0.0.2\0", START)
      clock.control("/perf B\0", START)
      clock.receive(Timing::PtpPacket.awakening_announcement(42, 248, 248), "127.0.0.2", START)
      measure("clock_follow", count) do |index|
        time, bytes = packets[index]
        clock.receive(bytes, "127.0.0.2", time)
      end
    end

    2.times do
      measure("time_difference", count * 4) do |index|
        delta = index.even? ? index : -index
        raise "Incorrect signed time difference" unless Timing::RtpArithmetic.time_difference(START + delta, START) == delta
      end
    end

    measure_shared_memory(count)
  end

  def self.follow_packets(count)
    random = Random.new(71)
    Array.new(count) do |index|
      time = START + index * 125_000_000
      origin = time + 9_000_000_000 + random.rand(-10_000_000..10_000_000)
      correction = random.rand(-2000..2000)
      bytes = "\0".b * 44
      bytes[0, 4] = [0x18, 2, 44].pack("CCn")
      bytes[8, 8] = [(correction * 65536) & MASK64].pack("Q>")
      seconds, nanoseconds = origin.divmod(1_000_000_000)
      bytes[34, 10] = [seconds >> 32, seconds & 0xffffffff, nanoseconds].pack("nNN")
      [time, bytes.freeze]
    end
  end

  def self.measure_shared_memory(count)
    name = "/shairport2-timing-benchmark-#{Process.pid}-#{SecureRandom.hex(8)}"
    owner = Timing::SharedClockMemory.create(name: name)
    reader = Timing::SharedClockMemory.open(name: name)
    sample = Timing::ClockSample.new(42, 100, 200, 50)
    owner.publish(sample)

    2.times do
      measure("shared_read_stable", count) do
        raise "Incorrect stable clock sample" unless reader.read.sample == sample
      end
      measure("shared_publish_read", count / 4) do |index|
        value = Timing::ClockSample.new(42, 100 + index, 200, 50)
        owner.publish(value)
        raise "Incorrect published clock sample" unless reader.read.sample == value
      end
      owner.publish(sample)
    end
  ensure
    reader&.close
    owner&.close
  end

  def self.measure(label, count)
    GC.start
    allocated_before = GC.stat(:total_allocated_objects)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW)
    count.times { |index| yield index }
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC_RAW) - started
    allocated = GC.stat(:total_allocated_objects) - allocated_before
    puts format("%-20s %7.3f us/op %6.2f objects/op", label, elapsed * 1e6 / count, allocated.fdiv(count))
  end
end

iterations = Integer(ARGV.fetch(0, "100000"))
abort "Provide at least four iterations" if iterations < 4
TimingBenchmark.run(iterations)
