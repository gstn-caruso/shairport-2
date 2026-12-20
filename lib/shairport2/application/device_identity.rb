require "base64"
require "digest/md5"
require "digest/sha1"
require "securerandom"

module Shairport2
  DeviceIdentity = Data.define(:device_id, :pi, :psi, :pgid, :features, :fex, :status_flags) do
    def self.from(network, random_uuid: SecureRandom.method(:uuid))
      namespace = ["01d7c1376316455da52fdfb529f26adf"].pack("H*")
      pi = uuid(Digest::SHA1.digest(namespace + network.airplay_device_id.b).bytes.first(16), 5)
      psi = uuid(Digest::MD5.digest(network.ap1_prefix.pack("C*")).bytes, 4)
      features = 0x00018340405c4a00
      fex = Base64.strict_encode64([features].pack("Q<")).split("=").first
      status_flags = (1 << 2) | (network.password ? 1 << 7 : 0)
      new(device_id: network.airplay_device_id.dup.freeze, pi: pi.freeze, psi: psi.freeze,
          pgid: random_uuid.call.freeze, features: features, fex: fex.freeze, status_flags: status_flags)
    end

    def self.uuid(bytes, version)
      bytes[6] = (bytes[6] & 0x0f) | (version << 4)
      bytes[8] = (bytes[8] & 0x3f) | 0x80
      hex = bytes.pack("C*").unpack1("H*")
      [hex[0, 8], hex[8, 4], hex[12, 4], hex[16, 4], hex[20, 12]].join("-")
    end

    private_class_method :uuid
  end
end
