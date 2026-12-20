require "minitest/autorun"
require "timeout"
require "shairport2/protocol/rtsp/server"
require "shairport2/protocol/rtsp/conversation"
require "shairport2/pairing/pairing_session"

class RtspServerTest < Minitest::Test
  RTSP = Shairport2::Protocol::RTSP
  Pairing = Shairport2::Pairing
  class SessionPort
    attr_reader :socket, :closed
    attr_accessor :client_name
    def initialize(socket)
      @socket = socket
      @pairing = Pairing::PairingSession.new(device_id: "00:11:22:33:44:55")
    end
    def stopped? = @socket.closed? || @stopped
    def close_after_response = @stopped = true
    def pair_setup(body) = @pairing.setup(body)
    def control_cipher = @pairing.control_cipher
    def close
      @closed = true
      @socket.close unless @socket.closed?
    end
  end

  def setup
    @sessions = Queue.new
    @diagnostics = Queue.new
    factory = ->(socket, _connection_id) do
      session = SessionPort.new(socket)
      @sessions << session
      router = RTSP::Router.new(session: session, information: nil, source_version: "366.0")
      RTSP::Conversation.new(session: session, router: router, diagnostic: ->(*entry) { @diagnostics << entry })
    end
    @server = RTSP::Server.new(host: "127.0.0.1", port: 0, conversation_factory: factory,
                               timeout_seconds: 60, diagnostic: ->(*entry) { @diagnostics << entry })
    @worker = Thread.new { @server.run }
    @clients = []
  end

  def teardown
    @server.stop
    Timeout.timeout(3) { @worker.join }
    @clients.each { |client| client.close unless client.closed? }
    assert @diagnostics.empty?, "unexpected diagnostic: #{@diagnostics.pop.inspect unless @diagnostics.empty?}"
  end

  def test_tcp_listener_processes_coalesced_and_partial_requests_and_closes_after_response
    client = connect
    client.write("OPTIONS / RTSP/1.0\r\nCSeq: 1\r")
    client.write("\n\r\nRECORD / RTSP/1.0\r\nCSeq: 2\r\n\r\n")
    first = response(client)
    second = response(client)
    assert_equal [200, "1"], [first[:status], first[:headers]["CSeq"]]
    assert_equal [200, "2", "0"], [second[:status], second[:headers]["CSeq"], second[:headers]["Audio-Latency"]]
    plist = Shairport2::Protocol::AP2::PropertyList.dump({})
    client.write(packet("TEARDOWN", "/", 3, plist))
    assert_equal "close", response(client)[:headers]["Connection"]
    assert_raises(EOFError) { Timeout.timeout(3) { client.readpartial(1) } }
  end

  def test_plaintext_pair_setup_switches_to_authenticated_rtsp_on_next_read
    client = connect
    srp = Pairing::Srp::Client.new(password: "3939")
    tlv = Pairing::Tlv
    first = tlv.new.add_byte(:state, 1).add_byte(:method, 0).add_byte(:flags, 0x10).encode
    client.write(packet("POST", "/pair-setup", 1, first))
    challenge = tlv.parse(response(client)[:body])
    proof = srp.challenge(challenge[:salt], challenge[:public_key])
    second = tlv.new.add_byte(:state, 3).add(:public_key, srp.public_key).add(:proof, proof).encode
    client.write(packet("POST", "/pair-setup", 2, second))
    confirmation = response(client)
    assert_equal 200, confirmation[:status]
    assert srp.verify(tlv.parse(confirmation[:body])[:proof])
    cipher = Pairing::ChannelCipher.new(secret: srp.shared_secret, role: :client, channel: :control)
    encrypted = Pairing::EncryptedStream.new(client, cipher: cipher)
    encrypted.write(packet("OPTIONS", "/", 3))
    assert_equal "3", response(encrypted)[:headers]["CSeq"]
    encrypted.write(packet("RECORD", "/", 4))
    assert_equal "0", response(encrypted)[:headers]["Audio-Latency"]
  end

  def test_coalesced_plaintext_pairing_response_and_first_encrypted_request
    client, socket = Socket.pair(:UNIX, :STREAM, 0)
    session = SessionPort.new(socket)
    secret = "x".b * 32
    session.define_singleton_method(:pair_setup) do |_body|
      @switch_cipher = Pairing::ChannelCipher.new(secret: secret, role: :server, channel: :control)
      Pairing::PairingSession::Reply.new(200, "done".b, :none, nil)
    end
    session.define_singleton_method(:control_cipher) { @switch_cipher }
    router = RTSP::Router.new(session: session, information: nil, source_version: "366.0")
    conversation = RTSP::Conversation.new(session: session, router: router)
    cipher = Pairing::ChannelCipher.new(secret: secret, role: :client, channel: :control)
    client.write(packet("POST", "/pair-setup", 1, "go") + cipher.encrypt(packet("OPTIONS", "/", 2)))
    worker = Thread.new { conversation.run }
    assert_equal "done", response(client)[:body]
    encrypted = Pairing::EncryptedStream.new(client, cipher: cipher)
    assert_equal "2", response(encrypted)[:headers]["CSeq"]
  ensure
    client&.close
    Timeout.timeout(3) { worker&.join }
  end

  def test_stop_interrupts_connections_waiting_for_input
    first = connect
    second = connect
    sessions = 2.times.map { Timeout.timeout(3) { @sessions.pop } }
    @server.stop
    Timeout.timeout(3) { @worker.join }
    assert sessions.all?(&:closed)
    [first, second].each { |client| assert_raises(EOFError) { Timeout.timeout(3) { client.readpartial(1) } } }
  end

  private

  def connect
    TCPSocket.new("127.0.0.1", @server.port).tap { |socket| @clients << socket }
  end

  def packet(method, path, sequence, body = "".b)
    "#{method} #{path} RTSP/1.0\r\nCSeq: #{sequence}\r\nContent-Length: #{body.bytesize}\r\n\r\n".b + body
  end

  def response(stream)
    Timeout.timeout(3) do
      header = +"".b
      header << stream.readpartial(1) until header.end_with?("\r\n\r\n")
      lines = header.split("\r\n")
      status = lines.shift.split[1].to_i
      headers = lines.to_h { |line| line.split(": ", 2) }
      length = headers.fetch("Content-Length").to_i
      body = +"".b
      body << stream.readpartial(length - body.bytesize) until body.bytesize == length
      {status: status, headers: headers, body: body}
    end
  end
end
