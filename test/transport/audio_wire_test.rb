require "minitest/autorun"
require_relative "audio_wire_fixture"
require "shairport2/transport/realtime_audio"
require "shairport2/transport/buffered_audio_block"

class AudioWireTest < Minitest::Test
  Wire = Shairport2::Transport

  def test_realtime_golden_payload_and_authenticated_boundaries
    wire = AudioWireFixture::GOLDEN.dup
    result = Wire::RealtimeEncryptedAudio.decode(wire.byteslice(2..), AudioWireFixture::KEY)
    wire.clear
    assert_equal 0xcdef, result.sequence
    assert_equal 0x01020304, result.timestamp
    assert_equal AudioWireFixture::PLAINTEXT, result.plaintext
    empty = Wire::RealtimeEncryptedAudio.decode(AudioWireFixture.encrypt("").byteslice(2..), AudioWireFixture::KEY)
    assert_empty empty.plaintext
    maximum = (0...4060).map { |index| index % 251 }.pack("C*")
    assert_equal maximum, Wire::RealtimeEncryptedAudio.decode(AudioWireFixture.encrypt(maximum).byteslice(2..), AudioWireFixture::KEY).plaintext
    [0, 33, 4095].each do |length|
      error = assert_raises(Wire::TransportError) { Wire::RealtimeEncryptedAudio.decode("\0" * length, AudioWireFixture::KEY) }
      assert_equal(length < 34 ? :too_short : :too_large, error.kind)
    end
  end

  def test_buffered_golden_metadata_and_aac_headers
    block = Wire::BufferedAudioBlock.parse(AudioWireFixture::GOLDEN)
    assert_equal [0x2bcdef, 0x01020304, 0x16000000], [block.sequence, block.timestamp, block.ssrc]
    assert_equal AudioWireFixture::PLAINTEXT, block.prepare(codec: :alac, key: AudioWireFixture::KEY, input_rate: 44_100)
    cases = [[44_100, 2, "fff9508002fffc"], [48_000, 2, "fff94c8002fffc"],
             [48_000, 7, "fff94dc002fffc"], [32_000, 2, "fff9508002fffc"]]
    cases.each do |rate, channels, header|
      prepared = block.prepare(codec: :aac, aac_channel_configuration: channels, key: AudioWireFixture::KEY, input_rate: rate)
      assert_equal [header].pack("H*") + AudioWireFixture::PLAINTEXT, prepared
    end
  end

  def test_mutation_and_key_validation
    [4, 8, 12, 43, 51].each do |offset|
      wire = AudioWireFixture::GOLDEN.dup
      wire.setbyte(offset, wire.getbyte(offset) ^ 1)
      error = assert_raises(Wire::TransportError) do
        Wire::RealtimeEncryptedAudio.decode(wire.byteslice(2..), AudioWireFixture::KEY)
      end
      assert_equal :authentication_failed, error.kind
      block = Wire::BufferedAudioBlock.parse(wire)
      error = assert_raises(Wire::TransportError) do
        block.prepare(codec: :alac, key: AudioWireFixture::KEY, input_rate: 44_100)
      end
      assert_equal :authentication_failed, error.kind
    end
    wire = AudioWireFixture::GOLDEN.dup
    wire.setbyte(3, 0xee)
    assert_equal 0xcdee, Wire::RealtimeEncryptedAudio.decode(wire.byteslice(2..), AudioWireFixture::KEY).sequence
    [[], [0], Array.new(33, 0)].each do |key|
      error = assert_raises(Wire::TransportError) { Wire::RealtimeEncryptedAudio.decode(wire.byteslice(2..), key.pack("C*")) }
      assert_equal(key.empty? ? :missing_key : :invalid_key_size, error.kind)
    end
  end

  def test_buffered_size_and_empty_plaintext
    [0, 35, 16_385].each do |size|
      assert_equal :invalid_size, assert_raises(Wire::TransportError) { Wire::BufferedAudioBlock.parse("\0" * size) }.kind
    end
    Wire::BufferedAudioBlock.parse("\0" * 36)
    Wire::BufferedAudioBlock.parse("\0" * 16_384)
    block = Wire::BufferedAudioBlock.parse(AudioWireFixture.encrypt(""))
    error = assert_raises(Wire::TransportError) do
      block.prepare(codec: :aac, key: AudioWireFixture::KEY, input_rate: 48_000)
    end
    assert_equal :empty_plaintext, error.kind
  end
  def test_datagram_boundaries_and_diagnostic_drop
    draws = [0.5, 0.500001, 0.49]
    ingress = Wire::RealUdpIngress.new(drop_fraction: 0.5, random: -> { draws.shift })
    key = AudioWireFixture::KEY
    assert_equal :read_error, ingress.handle("", key: key, error_code: 42).kind
    assert_equal :short_packet, ingress.handle(AudioWireFixture.encrypt(""), key: key).kind
    assert_equal :dropped, ingress.handle(AudioWireFixture::GOLDEN, key: key).kind
    received = ingress.handle(AudioWireFixture::GOLDEN, key: key)
    assert_equal :audio, received.kind
    assert_equal AudioWireFixture::PLAINTEXT, received.audio.plaintext
    assert_equal :dropped, ingress.handle(AudioWireFixture::GOLDEN, key: key).kind
    assert_empty draws
    ordinary = Wire::RealUdpIngress.new(random: -> { flunk "drawn with zero drop fraction" })
    assert_equal :missing_key, ordinary.handle(AudioWireFixture::GOLDEN, key: "").rejection
  end
end
