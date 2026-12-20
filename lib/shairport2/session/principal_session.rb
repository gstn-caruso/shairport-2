module Shairport2
  module Session
    Advertisement = Data.define(:status_flags, :group_id, :group_contains_leader)

    # A single receiver output may only be owned by one session. Selection and
    # its effects are serialized so a retiring player cannot affect its successor.
    class PrincipalSession
      def initialize(status_flags:, publish: ->(_snapshot) {})
        @mutex = Mutex.new
        @transitions = Mutex.new
        @selection_mutex = Mutex.new
        @status_flags = status_flags
        @publish = publish
      end

      def select(session)
        @transitions.synchronize do
          return false if session.stopped?

          # Cancel the previous session's command waits before waiting for its
          # output effects to finish. The transition lock serializes contenders.
          previous = @selection_mutex.synchronize { @current }
          previous.request_retirement if previous && !previous.equal?(session)
          @mutex.synchronize do
            if @current && !@current.equal?(session)
              previous = @current
              clear_selection
              begin
                previous.retire
              rescue Exception
                publish_selection
                raise
              end
            end
            if session.stopped?
              publish_selection if @current.nil?
              return false
            end

            @selection_mutex.synchronize do
              @current = session
              @status_flags |= 1 << 11
              @publish.call(snapshot)
            end
            true
          end
        end
      end

      def release(session)
        @mutex.synchronize do
          return false unless @current.equal?(session)

          clear_selection
          begin
            session.stop_media
          ensure
            publish_selection
          end
          true
        end
      end

      def current?(session)
        @selection_mutex.synchronize { @current.equal?(session) && !session.stopped? }
      end

      def with_current(session)
        @mutex.synchronize { yield if @current.equal?(session) && !session.stopped? }
      end

      def status_flags
        @selection_mutex.synchronize { @status_flags }
      end

      def advertisement
        @selection_mutex.synchronize { snapshot }
      end

      def home_access=(enabled)
        @selection_mutex.synchronize do
          flags = enabled ? @status_flags | (1 << 10) : @status_flags & ~(1 << 10)
          if flags != @status_flags
            @status_flags = flags
            @publish.call(snapshot)
          end
        end
      end

      def feedback
        current = @selection_mutex.synchronize { @current }
        current&.feedback
      end

      private

      # Status queries and user hooks may communicate through RTSP while a
      # media transition retains exclusive output ownership.
      def clear_selection
        @selection_mutex.synchronize do
          @current = nil
          @status_flags &= ~(1 << 11)
        end
      end

      def publish_selection
        @selection_mutex.synchronize { @publish.call(snapshot) }
      end

      def snapshot
        Advertisement.new(status_flags: @status_flags, group_id: @current&.group_id,
                          group_contains_leader: @current&.group_contains_leader || false)
      end
    end
  end
end
