module Shairport2
  module Transport
    ResendOutcome = Data.define(:status, :error_code)

    class ResendCoordinator
      def initialize(random: -> { Random.rand })
        @random = random
        @mutex = Mutex.new
        @last_failure_ns = 0
      end

      def request(active:, peer:, channel:, first:, count:, now_ns:, drop_fraction: 0)
        @mutex.synchronize do
          return ResendOutcome.new(:inactive, 0) unless active
          return ResendOutcome.new(:no_peer, 0) unless peer

          elapsed = (now_ns - @last_failure_ns) & ((1 << 64) - 1)
          if !@last_failure_ns.zero? && elapsed <= 300_000_000
            return ResendOutcome.new(:suppressed, 0)
          end
          if !drop_fraction.zero? && !(@random.call > drop_fraction)
            @last_failure_ns = now_ns
            return ResendOutcome.new(:dropped, 0)
          end
          packet = [0x80, 0xd5, 0, 1, first, count].pack("C4n2")
          sent = channel.send_to(packet, peer)
          @last_failure_ns = sent.count == -1 ? now_ns : 0
          ResendOutcome.new(sent.count == -1 ? :send_failed : :sent, sent.error_code)
        end
      end

      def reset
        @mutex.synchronize { @last_failure_ns = 0 }
      end
    end
  end
end
