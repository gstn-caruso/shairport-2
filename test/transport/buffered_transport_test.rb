require "minitest/autorun"
require "socket"
require "shairport2/transport/buffered_tcp_transport"
require "shairport2/transport/buffered_block_input"
require_relative "audio_wire_fixture"

class BufferedTransportTest < Minitest::Test
  Transport = Shairport2::Transport

  def test_bounded_queue_drains_before_eof
    queue = Transport::BoundedByteQueue.new(3)
    writer = Thread.new do
      queue.append("abcdef")
      queue.finish
    end
    assert_equal "abcd", queue.read_exact(4).bytes
    final = queue.read_exact(4)
    assert_equal :end_of_stream, final.status
    assert_equal "ef", final.bytes
    assert_equal 2, final.count
    writer.value
  ensure
    queue&.stop
    writer&.join
  end

  def test_real_listener_receives_fragmented_length_prefixed_audio_and_eof
    listener = TCPServer.new("127.0.0.1", 0)
    transport = Transport::BufferedTcpTransport.new(listener, capacity: 7)
    transport.start
    client = TCPSocket.new("127.0.0.1", listener.local_address.ip_port)
    wire = AudioWireFixture::GOLDEN
    record = [wire.bytesize + 2].pack("n") + wire
    sender = Thread.new do
      record.bytes.each_slice(3) { |slice| client.write(slice.pack("C*")) }
      client.close
    end
    read = Transport::BufferedBlockInput.read(transport)
    assert_equal :complete, read.status
    assert_equal wire, read.bytes
    assert_equal wire.bytesize + 2, read.declared_length
    assert_equal :channel_closed, Transport::BufferedBlockInput.read(transport).status
    sender.value
  ensure
    transport&.stop
    client&.close unless client&.closed?
    listener&.close unless listener&.closed?
    sender&.join
  end

  def test_stop_wakes_consumer_and_preserves_borrowed_listener
    listener = TCPServer.new("127.0.0.1", 0)
    transport = Transport::BufferedTcpTransport.new(listener, capacity: 2)
    transport.start
    reader = Thread.new { transport.read_exact(2) }
    transport.stop
    assert_equal :stopped, reader.value.status
    refute listener.closed?
  ensure
    transport&.stop
    listener&.close unless listener&.closed?
    reader&.join
  end
end
