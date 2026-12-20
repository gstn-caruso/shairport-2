require "shairport2/pairing/crypto"

module AudioWireFixture
  KEY = (0...32).to_a.pack("C*").freeze
  PLAINTEXT = ["102132435465768798a9bacbdcedfe0f"].pack("H*").freeze
  GOLDEN = ["80abcdef0102030416000000ffc797bbf1e9de1b8816521d5601d951585d00f510347ff94dc209099218e9c10102030405060708"]
    .pack("H*").freeze

  def self.encrypt(payload = PLAINTEXT, ssrc: 0x16000000, timestamp: 0x01020304, sequence: 0x80abcdef)
    header = [sequence, timestamp, ssrc].pack("N3")
    nonce = "\0" * 4 + (1..8).to_a.pack("C*")
    encrypted = Shairport2::Pairing::Crypto.chacha20_poly1305_encrypt(key: KEY, nonce: nonce,
      plaintext: payload, aad: header.byteslice(4, 8))
    header + encrypted + nonce.byteslice(4, 8)
  end
end
