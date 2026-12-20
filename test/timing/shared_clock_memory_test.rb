require "minitest/autorun"
require "securerandom"
require "shairport2/timing/shared_clock_memory"

class SharedClockMemoryTest < Minitest::Test
  Memory = Shairport2::Timing::SharedClockMemory
  ClockSample = Shairport2::Timing::ClockSample

  def setup
    @name = "/shairport2-ruby-test-#{Process.pid}-#{SecureRandom.hex(8)}"
  end

  def teardown
    @reader&.close
    @writer&.close
  end

  def test_owner_initializes_the_smi10_region_and_unlinks_it_at_close
    @writer = Memory.create(name: @name)
    @reader = Memory.open(name: @name)
    assert_equal 10, @reader.version
    assert_equal :clock_no_master, @reader.read.status
    assert_equal 0o644, File.stat("/dev/shm#{@name}").mode & 0o777
    @writer.close
    assert_raises(Errno::ENOENT) { Memory.open(name: @name) }
    assert_equal :clock_no_master, @reader.read.status
  end

  def test_publishes_all_unsigned_clock_fields_and_clears_mastership
    @writer = Memory.create(name: @name)
    @reader = Memory.open(name: @name)
    sample = ClockSample.new(42, 123_456, 2**64 - 1, 100_000)
    @writer.publish(sample)
    assert_equal :clock_ok, @reader.read.status
    assert_equal sample, @reader.read.sample
    @writer.publish(ClockSample.new(0, 0, 0, 0))
    assert_equal :clock_no_master, @reader.read.status
    assert_nil @reader.read.sample
  end

  def test_reuses_an_unchanged_reading_only_after_revalidating_memory
    @writer = Memory.create(name: @name)
    @reader = Memory.open(name: @name)
    sample = ClockSample.new(42, 123_456, 100, 100_000)
    @writer.publish(sample)
    initial = @reader.read
    assert_same initial, @reader.read

    File.open("/dev/shm#{@name}", "r+b") do |file|
      file.pwrite([43].pack("Q"), Memory::Region.offset_of(:main))
      assert_equal :clock_data_unavailable, @reader.read.status
    end

    changed = sample.with(master_clock_id: 43)
    @writer.publish(changed)
    current = @reader.read
    assert_equal changed, current.sample
    assert_same current, @reader.read

    @writer.publish(ClockSample.new(0, 0, 0, 0))
    assert_equal :clock_no_master, @reader.read.status
    assert_nil @reader.read.sample
  end

  def test_exclusive_creation_preserves_an_existing_owner
    @writer = Memory.create(name: @name)
    sample = ClockSample.new(42, 123, 100, 1)
    @writer.publish(sample)
    assert_raises(Errno::EEXIST) { Memory.create(name: @name) }
    @reader = Memory.open(name: @name)
    assert_equal sample, @reader.read.sample
  end

  def test_distinguishes_uninitialized_wrong_version_and_inconsistent_snapshots
    @writer = Memory.create(name: @name)
    @reader = Memory.open(name: @name)
    File.open("/dev/shm#{@name}", "r+b") do |file|
      file.pwrite([0].pack("S"), 0)
      assert_equal :clock_service_unavailable, @reader.read.status
      file.pwrite([9].pack("S"), 0)
      assert_equal :clock_version_mismatch, @reader.read.status
      assert_equal 9, @reader.version
      file.pwrite([10].pack("S"), 0)
      file.pwrite([5].pack("Q"), Memory::Region.offset_of(:main))
      assert_equal :clock_data_unavailable, @reader.read.status
      assert_equal 0, @reader.version
    end
  end

  def test_rejects_truncated_objects_before_mapping
    @writer = Memory.create(name: @name)
    File.truncate("/dev/shm#{@name}", 1)
    assert_raises(Errno::EINVAL) { Memory.open(name: @name) }
  end

  def test_closed_and_read_only_mappings_cannot_publish
    @writer = Memory.create(name: @name)
    @reader = Memory.open(name: @name)
    sample = ClockSample.new(42, 123, 100, 1)
    assert_raises(IOError) { @reader.publish(sample) }
    @reader.close
    assert_equal :clock_data_unavailable, @reader.read.status
    assert_equal 0, @reader.version
    assert_raises(IOError) { @reader.publish(sample) }
    @writer.close
    assert_raises(IOError) { @writer.publish(sample) }
  end

  def test_mapping_limit_failure_removes_the_owned_shared_memory
    pid = fork do
      Process.setrlimit(:MEMLOCK, 0, 0)
      begin
        unexpected = Memory.create(name: @name)
        unexpected.close
        exit! 1
      rescue Errno::EAGAIN, Errno::EPERM, Errno::ENOMEM
        exit! 0
      end
    end
    _, status = Process.waitpid2(pid)
    assert status.success?, "expected MAP_LOCKED failure with a zero lock limit"
    assert_raises(Errno::ENOENT) { Memory.open(name: @name) }
  end

  def test_sizing_limit_failure_removes_the_owned_shared_memory
    pid = fork do
      Signal.trap("XFSZ", "IGNORE")
      Process.setrlimit(:FSIZE, 0, 0)
      begin
        unexpected = Memory.create(name: @name)
        unexpected.close
        exit! 1
      rescue Errno::EFBIG
        exit! 0
      end
    end
    _, status = Process.waitpid2(pid)
    assert status.success?, "expected ftruncate failure with a zero file-size limit"
    assert_raises(Errno::ENOENT) { Memory.open(name: @name) }
  end
end
