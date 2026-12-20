# SPDX-License-Identifier: GPL-2.0-only
# SMI10 structure and publication protocol adapted from NQPTP.
# Copyright (c) 2021--2025 Mike Brady.

require_relative "../native/posix_shared_memory"
require_relative "clock_sample"

module Shairport2
  module Timing
    class SharedClockMemory
      NativeMemory = Native::PosixSharedMemory
      VERSION = 10
      DEFAULT_NAME = "/nqptp"

      class Record < FFI::Struct
        layout :master_clock_id, :uint64,
               :local_time, :uint64,
               :local_to_master_time_offset, :uint64,
               :master_clock_start_time, :uint64
      end

      class Region < FFI::Struct
        layout :version, :uint16,
               :main, Record.by_value,
               :secondary, Record.by_value
      end

      MAIN_OFFSET = Region.offset_of(:main)
      SECONDARY_OFFSET = Region.offset_of(:secondary)
      RECORD_SIZE = Record.size
      UNAVAILABLE_READING = ClockReading.new(:clock_data_unavailable, nil)

      def self.create(name: DEFAULT_NAME)
        flags = Fcntl::O_RDWR | Fcntl::O_CREAT | Fcntl::O_EXCL | NativeMemory::O_CLOEXEC
        fd = NativeMemory.check(NativeMemory.shm_open(name, flags, 0o600),
                                "create shared memory #{name}; stop any existing NQPTP service and resolve a stale object before restarting")
        pointer = nil
        begin
          NativeMemory.check(NativeMemory.fchmod(fd, 0o644), "fchmod #{name}")
          NativeMemory.check(NativeMemory.ftruncate(fd, Region.size), "ftruncate #{name}")
          pointer = NativeMemory.map(fd, Region.size, NativeMemory::PROT_READ | NativeMemory::PROT_WRITE,
                                     NativeMemory::MAP_SHARED | NativeMemory::MAP_LOCKED)
          pointer.put_bytes(0, "\0" * Region.size)
          pointer.put_uint16(0, VERSION)
          Native::MemoryFence.synchronize
          new(pointer, name: name)
        rescue Exception
          NativeMemory.munmap(pointer, Region.size) if pointer
          NativeMemory.shm_unlink(name)
          raise
        ensure
          NativeMemory.close(fd)
        end
      end

      def self.open(name: DEFAULT_NAME)
        fd = NativeMemory.check(NativeMemory.shm_open(name, Fcntl::O_RDONLY, 0), "open #{name}")
        begin
          size = IO.for_fd(fd, autoclose: false).stat.size
          raise Errno::EINVAL, "shared memory #{name} is too small" if size < Region.size

          pointer = NativeMemory.map(fd, Region.size, NativeMemory::PROT_READ, NativeMemory::MAP_SHARED)
          new(pointer)
        ensure
          NativeMemory.close(fd)
        end
      end

      def initialize(pointer, name: nil)
        @pointer = pointer
        @owned_name = name
        @mutex = Mutex.new
        @last_snapshot = @last_reading = nil
      end
      private_class_method :new

      def close
        @mutex.synchronize do
          return unless @pointer

          pointer, @pointer = @pointer, nil
          @last_snapshot = @last_reading = nil
          begin
            NativeMemory.check(NativeMemory.munmap(pointer, Region.size), "munmap shared memory")
          ensure
            NativeMemory.check(NativeMemory.shm_unlink(@owned_name), "remove #{@owned_name}") if @owned_name
          end
        end
        nil
      end

      def version
        @mutex.synchronize { snapshot&.unpack1("S") || 0 }
      end

      def read
        @mutex.synchronize do
          bytes = snapshot
          return UNAVAILABLE_READING unless bytes
          return @last_reading if bytes == @last_snapshot

          reading = decode_reading(bytes)
          @last_snapshot = bytes
          @last_reading = reading
        end
      end

      def publish(sample)
        @mutex.synchronize do
          raise IOError, "shared memory is not open for publication" unless @pointer && @owned_name

          bytes = sample.deconstruct.pack("Q4")
          @pointer.put_bytes(MAIN_OFFSET, bytes)
          Native::MemoryFence.synchronize
          @pointer.put_bytes(SECONDARY_OFFSET, bytes)
          Native::MemoryFence.synchronize
        end
        sample
      end

      private

      def snapshot
        return unless @pointer

        # Always revalidate the primary and secondary with the reference's
        # memory-ordering barriers, even when the decoded sample is cached.
        9.times do
          Native::MemoryFence.synchronize
          first = @pointer.get_bytes(0, SECONDARY_OFFSET)
          Native::MemoryFence.synchronize
          second = @pointer.get_bytes(SECONDARY_OFFSET, RECORD_SIZE)
          return first if first.byteslice(MAIN_OFFSET, RECORD_SIZE) == second

          sleep 0.000002
        end
        nil
      end

      def decode_reading(bytes)
        version = bytes.unpack1("S")
        return ClockReading.new(:clock_service_unavailable, nil) if version.zero?
        return ClockReading.new(:clock_version_mismatch, nil) if version != VERSION

        fields = bytes.unpack("Q4", offset: MAIN_OFFSET)
        return ClockReading.new(:clock_no_master, nil) if fields.first.zero?

        ClockReading.new(:clock_ok, ClockSample.new(*fields))
      end
    end
  end
end
