require "ffi"
require "fcntl"

module Shairport2
  module Native
    module PosixSharedMemory
      extend FFI::Library
      ffi_lib FFI::Library::LIBC

      PROT_READ = 1
      PROT_WRITE = 2
      MAP_SHARED = 1
      MAP_LOCKED = 0x2000
      MAP_FAILED = (1 << FFI::Platform::ADDRESS_SIZE) - 1
      O_CLOEXEC = 0x80000

      attach_function :shm_open, [:string, :int, :uint], :int
      attach_function :shm_unlink, [:string], :int
      attach_function :fchmod, [:int, :uint], :int
      attach_function :ftruncate, [:int, :long], :int
      attach_function :mmap, [:pointer, :size_t, :int, :int, :int, :long], :pointer
      attach_function :munmap, [:pointer, :size_t], :int
      attach_function :close, [:int], :int

      def self.check(result, operation)
        raise SystemCallError.new(operation, FFI.errno) if result == -1

        result
      end

      def self.map(fd, size, protection, flags)
        pointer = mmap(nil, size, protection, flags, fd, 0)
        raise SystemCallError.new("mmap shared memory", FFI.errno) if pointer.address == MAP_FAILED

        pointer
      end
    end

    module MemoryFence
      extend FFI::Library
      ffi_lib "libatomic.so.1"

      SEQUENTIALLY_CONSISTENT = 5
      attach_function :atomic_thread_fence, [:int], :void

      def self.synchronize
        atomic_thread_fence(SEQUENTIALLY_CONSISTENT)
      end
    end
  end
end
