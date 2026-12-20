module Shairport2
  module Transport
    class TransportError < StandardError
      attr_reader :kind, :error_code

      def initialize(kind, error_code = nil)
        @kind = kind
        @error_code = error_code
        super(error_code ? "#{kind}: #{error_code}" : kind.to_s)
      end
    end
  end
end
