require "minitest/autorun"
require "open3"
require "securerandom"
require "tmpdir"
require "shairport2/timing/shared_clock_memory"
require "shairport2/timing/clock_identity"

class Smi10InteroperabilityTest < Minitest::Test
  Memory = Shairport2::Timing::SharedClockMemory
  Sample = Shairport2::Timing::ClockSample
  NativeMemory = Shairport2::Native::PosixSharedMemory

  def test_native_layout_matches_the_reference_header_and_linux_constants
    expressions = {
      "sizeof(struct shm_structure)" => Memory::Region.size,
      "sizeof(shm_structure_set)" => Memory::Record.size,
      "NQPTP_SHM_STRUCTURES_VERSION" => Memory::VERSION,
      "MAP_SHARED" => NativeMemory::MAP_SHARED,
      "MAP_LOCKED" => NativeMemory::MAP_LOCKED,
      "PROT_READ" => NativeMemory::PROT_READ,
      "PROT_WRITE" => NativeMemory::PROT_WRITE,
      "O_CLOEXEC" => NativeMemory::O_CLOEXEC,
      "sizeof(off_t)" => FFI.type_size(:long),
      "offsetof(struct sockaddr_ll, sll_halen)" => Shairport2::Timing::ClockIdentity::HARDWARE_LENGTH_OFFSET,
      "offsetof(struct sockaddr_ll, sll_addr)" => Shairport2::Timing::ClockIdentity::HARDWARE_ADDRESS_OFFSET,
      "sizeof(((struct sockaddr_ll *)0)->sll_addr)" => Shairport2::Timing::ClockIdentity::HARDWARE_ADDRESS_CAPACITY
    }
    Memory::Region.members.each do |member|
      expressions["offsetof(struct shm_structure, #{member})"] = Memory::Region.offset_of(member)
    end
    Memory::Record.members.each do |member|
      expressions["offsetof(shm_structure_set, #{member})"] = Memory::Record.offset_of(member)
    end
    statements = expressions.keys.map { |expr| %Q{printf("%zu\\n", (size_t)#{expr});} }
    source = <<~C
      #include <stddef.h>
      #include <stdio.h>
      #include <fcntl.h>
      #include <linux/if_packet.h>
      #include <sys/mman.h>
      #include "timing/nqptp-shm-structures.h"
      int main(void) { #{statements.join("\n")} }
    C
    Dir.mktmpdir do |directory|
      binary = File.join(directory, "abi")
      _, errors, status = Open3.capture3("cc", "-I", "src", "-x", "c", "-o", binary, "-", stdin_data: source)
      assert status.success?, errors
      output, errors, status = Open3.capture3(binary)
      assert status.success?, errors
      assert_equal expressions.values, output.lines.map { |line| Integer(line) }
    end
  end

  def test_ruby_reader_observes_consistent_samples_during_native_publication
    with_peer("write") do |name, output, pid, count|
      reader = Memory.open(name: name)
      begin
        observed = 0
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        until observed == count || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          reading = reader.read
          next unless reading.status == :clock_ok

          sample = reading.sample
          n = sample.master_clock_id
          assert_equal Sample.new(n, n * 2, n * 3, n * 4), sample
          observed = n
        end
        assert_equal count, observed
        assert pid.value.success?, output.read
      ensure
        reader.close
      end
    end
  end

  def test_native_reader_observes_consistent_samples_during_ruby_publication
    with_peer("read") do |_name, output, pid, count, writer|
      (1..count).each do |n|
        writer.publish(Sample.new(n, n * 2, n * 3, n * 4))
        sleep(0.0001) if n % 25 == 0
      end
      distinct = output.read
      assert pid.value.success?, distinct
      assert_operator Integer(distinct), :>, 1
    end
  end

  private

  def with_peer(mode)
    name = "/shairport2-smi10-#{Process.pid}-#{SecureRandom.hex(8)}"
    writer = Memory.create(name: name)
    Dir.mktmpdir do |directory|
      binary = File.join(directory, "peer")
      source = File.join(__dir__, "fixtures/smi10_peer.c")
      _, errors, status = Open3.capture3("cc", "-O2", "-I", "src", source, "-o", binary)
      assert status.success?, errors
      count = 2_000
      Open3.popen2e(binary, mode, name, count.to_s) do |input, output, pid|
        input.close
        assert IO.select([output], nil, nil, 5), "C peer did not start"
        assert_equal "ready\n", output.gets
        yield name, output, pid, count, writer
      end
    end
  ensure
    writer&.close
  end
end
