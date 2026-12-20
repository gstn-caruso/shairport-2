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
      end
      private_class_method :new

      def close
        @mutex.synchronize do
          return unless @pointer

          pointer, @pointer = @pointer, nil
          begin
            NativeMemory.check(NativeMemory.munmap(pointer, Region.size), "munmap shared memory")
          ensure
            NativeMemory.check(NativeMemory.shm_unlink(@owned_name), "remove #{@owned_name}") if @owned_name
          end
        end
        nil
      end

      def version
        snapshot&.first || 0
      end

      def read
        version, sample = snapshot
        status = if version.nil?
                   :clock_data_unavailable
                 elsif version.zero?
                   :clock_service_unavailable
                 elsif version != VERSION
                   :clock_version_mismatch
                 elsif sample.master_clock_id.zero?
                   :clock_no_master
                 else
                   :clock_ok
                 end
        ClockReading.new(status: status, sample: status == :clock_ok ? sample : nil)
      end

      def publish(sample)
        @mutex.synchronize do
          raise IOError, "shared memory is not open for publication" unless @pointer && @owned_name

          bytes = sample.deconstruct.pack("Q4")
          @pointer.put_bytes(Region.offset_of(:main), bytes)
          Native::MemoryFence.synchronize
          @pointer.put_bytes(Region.offset_of(:secondary), bytes)
          Native::MemoryFence.synchronize
        end
        sample
      end

      private

      def snapshot
        @mutex.synchronize do
          return unless @pointer

          # NQPTP writes the secondary record strictly after the primary. Read the
          # primary first with the same full memory-ordering barrier as its C reader.
          9.times do
            Native::MemoryFence.synchronize
            first = @pointer.get_bytes(0, Region.size)
            Native::MemoryFence.synchronize
            second = @pointer.get_bytes(Region.offset_of(:secondary), Record.size)
            main = first.byteslice(Region.offset_of(:main), Record.size)
            if main == second
              return [first.unpack1("S"), ClockSample.new(*main.unpack("Q4"))]
            end
            sleep 0.000002
          end
        end
        nil
      end
    end
  end
end
