require "minitest/autorun"
require "socket"
require "shairport2/transport/datagram_channel"
require "shairport2/transport/resend_coordinator"

class ControlDatagramTest < Minitest::Test
  Transport = Shairport2::Transport

  def bound_udp
    socket = Socket.new(Socket::AF_INET, Socket::SOCK_DGRAM, 0)
    socket.bind(Addrinfo.udp("127.0.0.1", 0))
    socket
  end

  def test_control_peer_capture_resend_and_shutdown
    receiver = bound_udp
    sender = bound_udp
    channel = Transport::DatagramChannel.new(receiver)
    peer = Transport::RemoteControlPeer.new
    channel.activate
    sender.sendmsg("anchor", 0, receiver.local_address)
    packet = channel.receive(timeout: 1)
    assert_equal :complete, packet.status
    assert_equal "anchor", packet.bytes
    assert peer.capture_if_absent(packet.peer)
    refute peer.capture_if_absent(receiver.local_address)
    coordinator = Transport::ResendCoordinator.new
    result = coordinator.request(active: true, peer: peer.snapshot, channel: channel,
                                 first: 65_535, count: 2, now_ns: 1)
    assert_equal :sent, result.status
    assert_equal "80d50001ffff0002", sender.recv(8).unpack1("H*")
    worker = Thread.new { channel.receive }
    channel.close
    assert_equal :stopped, worker.value.status
    assert receiver.closed?
  ensure
    channel&.close
    sender&.close
    receiver&.close unless receiver&.closed?
    worker&.join
  end

  def test_failure_suppression_includes_exact_interval
    coordinator = Transport::ResendCoordinator.new(random: -> { 0.5 })
    channel = Object.new
    channel.define_singleton_method(:send_to) do |bytes, _peer|
      Transport::DatagramSend.new(bytes.bytesize, 0, false)
    end
    assert_equal :inactive, coordinator.request(active: false, peer: nil, channel: channel, first: 1, count: 1, now_ns: 1).status
    assert_equal :no_peer, coordinator.request(active: true, peer: nil, channel: channel, first: 1, count: 1, now_ns: 1).status
    assert_equal :dropped, coordinator.request(active: true, peer: :peer, channel: channel, first: 1, count: 1, now_ns: 1, drop_fraction: 0.5).status
    assert_equal :suppressed, coordinator.request(active: true, peer: :peer, channel: channel, first: 1, count: 1, now_ns: 300_000_001).status
    assert_equal :sent, coordinator.request(active: true, peer: :peer, channel: channel, first: 1, count: 1, now_ns: 300_000_002).status
  end
end
