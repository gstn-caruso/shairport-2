module Shairport2
  module Audio
    OutputFormat = Data.define(:rate, :channels, :input_layout, :mixdown, :mixdown_layout,
                               :mapping_enabled, :channel_names, :device_names) do
      def initialize(rate:, channels:, input_layout: 0, mixdown: false, mixdown_layout: 0,
                     mapping_enabled: false, channel_names: [], device_names: "")
        super(rate: rate, channels: channels, input_layout: input_layout, mixdown: mixdown,
              mixdown_layout: mixdown_layout, mapping_enabled: mapping_enabled,
              channel_names: channel_names.map { |name| name.dup.freeze }.freeze,
              device_names: device_names.dup.freeze)
      end
    end
  end
end
