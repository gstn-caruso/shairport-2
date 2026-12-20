require_relative "../ap2/property_list"
require_relative "../../discovery/txt_records"
require_relative "../../volume/airplay_volume"

module Shairport2
  module Protocol
    module RTSP
      class Information
        TEMPLATE_PATH = File.expand_path("../../../../plists/get_info_response.xml", __dir__)

        def initialize(settings:, identity:, public_key:, state:)
          @network = settings.network
          @channels = settings.channels
          @identity = identity
          @public_key = public_key.b.freeze
          @state = state
          @template = AP2::PropertyList.load(File.binread(TEMPLATE_PATH)).freeze
          @txt = Discovery::TxtRecords.new(network: @network, identity: identity, public_key: public_key)
        end

        def info(session)
          status_flags = @state.status_flags
          @template.merge("psi" => @identity.psi, "featuresEx" => @identity.fex, "features" => @identity.features,
                          "statusFlags" => status_flags, "deviceID" => @identity.device_id, "pi" => @identity.pi,
                          "name" => text(@network.service_name), "model" => text(@network.model), "pk" => @public_key,
                          "senderAddress" => "#{session.peer_address}:#{session.peer_port}",
                          "initialVolume" => session.suggested_volume.value.to_f, "sourceVersion" => text(@network.srcvers),
                          "supportedFormats" => supported_formats,
                          "txtAirPlay" => @txt.info(status_flags: status_flags, group_id: session.group_id,
                                                    group_contains_leader: session.group_contains_leader))
        end

        def configure(plist)
          configuration = plist&.fetch("ConfigurationDictionary", nil)
          return {} unless configuration.is_a?(Hash) && configuration.key?("Enable_HK_Access_Control")

          enabled = configuration["Enable_HK_Access_Control"] == true
          @state.home_access = enabled
          return {} unless enabled

          {"Identifier" => @identity.pi, "Enable_HK_Access_Control" => true, "PublicKey" => @public_key,
           "Device_Name" => text(@network.service_name), "Access_Control_Level" => 0}
        end

        def feedback
          @state.feedback
        end

        private

        def supported_formats
          buffered = 0xe40000
          buffered |= 0x8000000000 unless @channels.six_channel_layout_mask.zero?
          buffered |= 0x10000000000 unless @channels.eight_channel_layout_mask.zero?
          {"audioStream" => 21235712, "bufferStream" => buffered}
        end

        def text(value)
          value.dup.force_encoding(Encoding::UTF_8)
        end
      end
    end
  end
end
