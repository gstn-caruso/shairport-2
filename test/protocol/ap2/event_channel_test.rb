require "minitest/autorun"
require "socket"
require "timeout"
require "shairport2/protocol/ap2/event_channel"

class EventChannelTest < Minitest::Test
  AP2 = Shairport2::Protocol::AP2
  Pairing = Shairport2::Pairing

  def read_command(stream)
    bytes = "".b
    until (boundary = bytes.index("\r\n\r\n"))
      bytes << stream.readpartial(4096)
    end
    headers = bytes.byteslice(0, boundary + 4)
    length = Integer(headers[/Content-Length: (\d+)/, 1])
    body = bytes.byteslice(boundary + 4..)
    body << stream.readpartial(length - body.bytesize) while body.bytesize < length
    [headers, AP2::PropertyList.load(body)]
  end

  def test_listener_posts_initial_update_info_and_closes_while_reply_is_blocked
    @event = AP2::EventChannel.new(local_address: "127.0.0.1", cipher: -> { nil },
      information: -> { { "deviceID" => "receiver", "txtAirPlay" => "binary".b } })
    @client = TCPSocket.new("127.0.0.1", @event.port)
    assert IO.select([@client], nil, nil, 2)
    header, plist = read_command(@client)
    assert_match(/\APOST \/command RTSP\/1.0\r\nContent-Length: \d+\r\nContent-Type: application\/x-apple-binary-plist\r\n\r\n\z/, header)
    assert_equal({ "type" => "updateInfo", "value" => { "deviceID" => "receiver", "txtAirPlay" => "binary".b } }, plist)
    stopper = Thread.new { @event.close }
    assert stopper.join(2), "close must interrupt the outstanding read"
    assert_raises(EOFError) { @client.readpartial(1) }
  ensure
    @event&.close
    @client&.close
  end

  def test_encrypted_update_info_and_periodic_master_volume_notification
    secret = "k" * 32
    cipher = Pairing::ChannelCipher.new(secret: secret, channel: :event, role: :server)
    ticks = Queue.new
    @event = AP2::EventChannel.new(local_address: "127.0.0.1", cipher: -> { cipher },
      information: -> { { "deviceID" => "receiver" } }, periodic: ->(notification) { ticks << notification.call(0.625) })
    @client = TCPSocket.new("127.0.0.1", @event.port)
    peer = Pairing::EncryptedStream.new(@client, cipher: Pairing::ChannelCipher.new(secret: secret, channel: :event, role: :client))
    assert IO.select([@client], nil, nil, 2)
    _, initial = read_command(peer)
    assert_equal({ "type" => "updateInfo", "value" => { "deviceID" => "receiver" } }, initial)
    peer.write("RTSP/1.0 200 OK\r\n\r\n")
    assert IO.select([@client], nil, nil, 2)
    _, notification = read_command(peer)
    assert_equal({ "value" => "dvlc", "volume" => 0.625, "type" => "sendMediaRemoteCommand",
      "params" => { "volume" => 0.625 } }, notification)
    peer.write("RTSP/1.0 200 OK\r\n\r\n")
    assert Timeout.timeout(2) { ticks.pop }
    refute @event.notify_volume(-0.1)
    refute @event.notify_volume(Float::NAN)
    @event.close
    final_ticks = ticks.size
    sleep 0.25
    assert_equal final_ticks, ticks.size
  ensure
    @event&.close
    @client&.close
  end

  def test_stop_before_accept_releases_listener_and_never_runs_initial_or_periodic
    calls = Queue.new
    @event = AP2::EventChannel.new(local_address: "127.0.0.1", cipher: -> { nil },
      information: -> { calls << :initial }, periodic: ->(_) { calls << :periodic })
    port = @event.port
    stops = 2.times.map { Thread.new { @event.close } }
    stops.each { |thread| assert thread.join(2) }
    assert calls.empty?
    assert_raises(Errno::ECONNREFUSED) { TCPSocket.new("127.0.0.1", port) }
  ensure
    @event&.close
  end

  def test_only_first_client_is_initialized_and_idle_close_is_cooperative
    calls = Queue.new
    @event = AP2::EventChannel.new(local_address: "127.0.0.1", cipher: -> { nil },
      information: -> { calls << :initial; {"name" => "receiver"} })
    @client = TCPSocket.new("127.0.0.1", @event.port)
    assert IO.select([@client], nil, nil, 2)
    read_command(@client)
    @client.write("OK")
    second = TCPSocket.new("127.0.0.1", @event.port)
    refute IO.select([second], nil, nil, 0.05)
    assert_equal :initial, calls.pop
    assert calls.empty?
    @event.close
  ensure
    second&.close
    @event&.close
    @client&.close
  end

  def test_stopping_during_cipher_registration_never_runs_initial_callback
    entering = Queue.new
    release = Queue.new
    initial = Queue.new
    @event = AP2::EventChannel.new(local_address: "127.0.0.1",
      cipher: -> { entering << true; release.pop; nil }, information: -> { initial << true; {} })
    @client = TCPSocket.new("127.0.0.1", @event.port)
    assert Timeout.timeout(2) { entering.pop }
    stopper = Thread.new { @event.close }
    # Shutdown of the accepted socket confirms close reached the registration barrier.
    assert IO.select([@client], nil, nil, 2)
    assert_raises(EOFError) { @client.readpartial(1) }
    release << true
    assert stopper.join(2)
    assert initial.empty?
  ensure
    release << true if release&.empty?
    @event&.close
    @client&.close
  end
end
