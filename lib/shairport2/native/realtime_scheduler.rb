require "ffi"

module Shairport2
  module Native
    module RealtimeScheduler
      extend FFI::Library
      ffi_lib FFI::Library::LIBC, FFI::Library::CURRENT_PROCESS

      SCHED_FIFO = 1
      attach_function :sched_setscheduler, [:int, :int, :pointer], :int
      attach_function :rb_thread_lock_native_thread, [], :bool

      def self.enable(priority)
        # CRuby's M:N scheduler may otherwise reuse the native thread for a
        # different Ruby task after changing its Linux scheduling policy.
        rb_thread_lock_native_thread
        parameter = FFI::MemoryPointer.new(:int)
        parameter.write_int(priority)
        if sched_setscheduler(0, SCHED_FIFO, parameter) == -1
          raise SystemCallError.new("sched_setscheduler", FFI.errno)
        end
      end
    end
  end
end
