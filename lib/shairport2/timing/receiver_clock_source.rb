require_relative "control_client"
require_relative "shared_clock_memory"

module Shairport2
  module Timing
    class ReceiverClockSource
      Unavailable = Class.new(StandardError)

      def initialize(name: SharedClockMemory::DEFAULT_NAME, control_host: "localhost", control_port: ControlClient::DEFAULT_PORT)
        @name = name
        @client = ControlClient.new(name: name, host: control_host, port: control_port)
        @mutex = Mutex.new
        @memory = nil
      end

      def start
        send_control("T")
        open
        version = @memory.version
        if version.zero?
          raise Unavailable, "NQPTP shared memory is not initialised or its clock data is inconsistent."
        end
        if version != SharedClockMemory::VERSION
          raise Unavailable, "NQPTP shared memory version #{version} is incompatible; version #{SharedClockMemory::VERSION} is required."
        end
        self
      rescue Unavailable
        close
        raise
      rescue SystemCallError => error
        close
        detail = SystemCallError.new(error.errno).message
        raise Unavailable, "NQPTP is required for AirPlay 2 and must be running with readable, complete shared memory: #{detail}."
      end

      def open
        @mutex.synchronize { @memory ||= SharedClockMemory.open(name: @name) }
        self
      end

      def close
        @mutex.synchronize do
          @memory&.close
          @memory = nil
        end
      end

      def read
        @mutex.synchronize do
          @memory&.read || ClockReading.new(:clock_data_unavailable, nil)
        end
      end

      def send_control(message)
        @client.send_message(message)
      end
    end
  end
end
