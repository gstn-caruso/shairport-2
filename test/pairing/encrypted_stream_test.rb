require "minitest/autorun"
require "shairport2/pairing/encrypted_stream"

class PairingEncryptedStreamTest < Minitest::Test
  Pairing = Shairport2::Pairing

  class MemoryIo
    attr_reader :output, :reads, :writes
    attr_accessor :write_size

    def initialize(chunks = [], write_size: 4096)
      @chunks = chunks
      @write_size = write_size
      @output = "".b
      @reads = @writes = 0
      @closed = false
    end

    def readpartial(_size)
      @reads += 1
      raise EOFError if @chunks.empty?

      @chunks.shift
    end

    def write(bytes)
      @writes += 1
      count = [bytes.bytesize, write_size].min
      @output << bytes.byteslice(0, count)
      count
    end

    def add(bytes) = @chunks << bytes
    def close = @closed = true
    def closed? = @closed
  end

  def cipher(role, channel: :control, suffix: "")
    Pairing::ChannelCipher.new(secret: "\0" * 32, role: role, channel: channel, salt_suffix: suffix)
  end

  def test_frame_returns_binary_plaintext_and_serves_leftovers_without_io
    message = "R\0TSP".b
    io = MemoryIo.new([cipher(:client).encrypt(message)])
    stream = Pairing::EncryptedStream.new(io, cipher: cipher(:server))
    assert_equal "R\0".b, stream.readpartial(2)
    assert_equal "TSP", stream.readpartial(8)
    assert_equal 1, io.reads
  end

  def test_complete_length_prefix_can_arrive_before_the_frame_and_survive_eof
    wire = cipher(:client).encrypt("message")
    io = MemoryIo.new([wire.byteslice(0, 2)])
    stream = Pairing::EncryptedStream.new(io, cipher: cipher(:server))
    assert_raises(EOFError) { stream.readpartial(100) }
    io.add(wire.byteslice(2..))
    assert_equal "message", stream.readpartial(100)
  end

  def test_initial_single_byte_length_fragment_preserves_reference_failure
    wire = cipher(:client).encrypt("message")
    io = MemoryIo.new([wire.byteslice(0, 1)])
    stream = Pairing::EncryptedStream.new(io, cipher: cipher(:server))
    assert_raises(IOError) { stream.readpartial(100) }
    io.add(wire.byteslice(1..))
    assert_equal "message", stream.readpartial(100)
  end

  def test_short_writes_complete_encrypted_frames_and_return_plaintext_count
    io = MemoryIo.new([], write_size: 3)
    stream = Pairing::EncryptedStream.new(io, cipher: cipher(:client))
    assert_equal 5, stream.write("R\0TSP")
    assert_equal 23, io.output.bytesize
    assert_equal 8, io.writes
    receiver = Pairing::EncryptedStream.new(MemoryIo.new([io.output]), cipher: cipher(:server))
    assert_equal "R\0TSP", receiver.readpartial(4096)
    io.write_size = 0
    assert_raises(IOError) { stream.write("more") }
  end

  def test_failed_authentication_does_not_release_partial_plaintext_or_advance_counter
    sender = cipher(:client)
    receiver = cipher(:server)
    first = sender.encrypt("good")
    second = sender.encrypt("tamper")
    corrupted = second.dup
    corrupted.setbyte(-1, corrupted.getbyte(-1) ^ 1)
    assert_raises(Pairing::ChannelCipher::AuthenticationError) { receiver.decrypt_available(first + corrupted) }
    decrypted = receiver.decrypt_available(first + second)
    assert_equal "goodtamper", decrypted.plaintext
    assert_equal first.bytesize + second.bytesize, decrypted.consumed
  end

  def test_coalesced_multiblock_plaintext_and_trailing_partial_prefix_are_preserved
    sender = cipher(:client)
    plaintext = "a" * 1025
    first = sender.encrypt(plaintext)
    second = sender.encrypt("next")
    assert_equal 1024, first.unpack1("v")
    assert_equal 1, first.unpack1("v", offset: 1024 + 18)
    io = MemoryIo.new([second.byteslice(1..)])
    stream = Pairing::EncryptedStream.new(io, cipher: cipher(:server), pending_encrypted: first + second.byteslice(0, 1))
    assert_equal plaintext.byteslice(0, 1000), stream.readpartial(1000)
    assert_equal plaintext.byteslice(1000..), stream.readpartial(1000)
    assert_equal 0, io.reads
    assert_equal "next", stream.readpartial(1000)
  end

  def test_event_and_data_channel_directions_match_both_roles_and_seed
    %i[control event data].each do |channel|
      suffix = channel == :data ? "18446744073709551615" : ""
      server = cipher(:server, channel: channel, suffix: suffix)
      client = cipher(:client, channel: channel, suffix: suffix)
      assert_equal "request", server.decrypt_available(client.encrypt("request")).plaintext
      assert_equal "reply", client.decrypt_available(server.encrypt("reply")).plaintext
    end
  end
end
