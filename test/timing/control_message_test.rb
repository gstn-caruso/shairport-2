require "minitest/autorun"
require "socket"
require "shairport2/timing/control_client"
require "shairport2/timing/control_message"

class ControlMessageTest < Minitest::Test
  Message = Shairport2::Timing::ControlMessage

  def test_accepts_null_or_newline_termination_and_upstream_numeric_addresses
    ["\0", "\n"].each do |terminator|
      message = Message.parse("/timing T 127.1 fe80::1%lo#{terminator}", name: "/timing")
      assert_equal "T", message.command
      assert_equal ["127.1", "fe80::1%lo"], message.peers
    end
    assert_nil Message.parse("/timing T localhost\0", name: "/timing")
  end

  def test_enforces_complete_datagram_size_including_terminator
    valid = "/timing T " + "127.0.0.1 " * 408 + "127.1\0"
    assert_equal 4096, valid.bytesize
    assert_equal 409, Message.parse(valid, name: "/timing").peers.size
    invalid = valid.sub("127.1\0", "127.01\0")
    assert_equal 4097, invalid.bytesize
    assert_nil Message.parse(invalid, name: "/timing")
  end

  def test_client_transmits_qualified_null_terminated_command
    UDPSocket.open do |receiver|
      receiver.bind("127.0.0.1", 0)
      client = Shairport2::Timing::ControlClient.new(name: "/timing", host: "127.0.0.1", port: receiver.addr[1])
      bytes = "/timing T 127.0.0.2 ::1\0"
      assert_equal bytes.bytesize, client.send_message("T 127.0.0.2 ::1")
      assert IO.select([receiver], nil, nil, 1)
      assert_equal bytes, receiver.recv(4096)
    end
  end
end
