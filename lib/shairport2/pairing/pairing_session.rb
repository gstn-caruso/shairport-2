require_relative "setup_server"
require_relative "verify_server"
require_relative "channel_cipher"

module Shairport2
  module Pairing
    class PairingSession
      Reply = Data.define(:status, :body, :diagnostic, :error)
      attr_reader :control_cipher, :event_cipher, :data_cipher

      def initialize(device_id:, password: nil, directory: nil)
        @device_id = device_id
        @password = password
        # The receiver's ordinary setup/verify use no directory callbacks; its
        # pairing management endpoints own the directory instead.
        release
      end

      def setup(bytes)
        return Reply.new(500, nil, :unconfigured, nil) unless @device_id

        begin
          @setup ||= SetupServer.new(device_id: @device_id, password: @password)
        rescue ArgumentError => error
          return Reply.new(500, nil, :setup_creation_failed, error.message)
        end
        body = @setup.exchange(bytes)
        secret = @setup.result&.shared_secret
        diagnostic = :none
        if secret
          begin
            @control_cipher = ChannelCipher.new(secret: secret, role: :server, channel: :control)
          rescue OpenSSL::OpenSSLError, ArgumentError
            @control_cipher = nil
            diagnostic = :control_cipher_failed
          end
          if @control_cipher
            begin
              @event_cipher = ChannelCipher.new(secret: secret, role: :server, channel: :event)
            rescue OpenSSL::OpenSSLError, ArgumentError
              @event_cipher = nil
              diagnostic = :event_cipher_failed
            end
          end
        end
        Reply.new(200, body, diagnostic, nil)
      rescue HomeKit::InvalidRequest => error
        Reply.new(470, nil, :setup_failed, error.message)
      end

      def verify(bytes)
        return Reply.new(500, nil, :unconfigured, nil) unless @device_id

        begin
          @verify ||= VerifyServer.new(device_id: @device_id)
        rescue ArgumentError => error
          return Reply.new(500, nil, :verify_creation_failed, error.message)
        end
        Reply.new(200, @verify.exchange(bytes), :none, nil)
      rescue HomeKit::InvalidRequest => error
        Reply.new(470, nil, :verify_failed, error.message)
      end

      def prepare_data_cipher(seed)
        secret = @setup&.result&.shared_secret
        return unless secret && seed.is_a?(Integer) && seed.between?(0, (1 << 64) - 1)

        @data_cipher = ChannelCipher.new(secret: secret, role: :server, channel: :data, salt_suffix: seed.to_s)
      rescue OpenSSL::OpenSSLError, ArgumentError
        @data_cipher = nil
      end

      def release
        @setup = @verify = @control_cipher = @event_cipher = @data_cipher = nil
      end
    end
  end
end
