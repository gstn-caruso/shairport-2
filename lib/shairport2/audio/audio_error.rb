module Shairport2
  module Audio
    class AudioError < StandardError
      attr_reader :kind, :native_code

      def initialize(kind, native_code = nil)
        @kind = kind
        @native_code = native_code
        super(native_code ? "#{kind}: #{native_code}" : kind.to_s)
      end
    end
  end
end
