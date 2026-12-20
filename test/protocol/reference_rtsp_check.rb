# Compare two already-running isolated receivers configured with the same
# synthetic device identity, name, software volume, and capabilities.
# Usage: bundle exec ruby -Ilib test/protocol/reference_rtsp_check.rb REFERENCE_PORT RUBY_PORT
require "socket"
require "timeout"
require "shairport2/protocol/ap2/property_list"
require "shairport2/pairing/setup_client"
require "shairport2/pairing/encrypted_stream"
require "shairport2/pairing/fair_play_setup"

class ReferenceRtspCheck
  Plist = Shairport2::Protocol::AP2::PropertyList
  Pairing = Shairport2::Pairing

  def initialize(reference_port, ruby_port)
    @ports = [reference_port, ruby_port]
  end

  def run
    compare(*@ports.map { |port| exercise(port) })
  end

  def compare(reference, candidate)
    raise "Different route inventory" unless reference.keys == candidate.keys

    reference.each do |label, expected|
      actual = candidate.fetch(label)
      raise "#{label}: reference=#{expected.inspect}\nRuby=#{actual.inspect}" unless expected == actual
    end
    puts "#{reference.size} RTSP responses match the reference receiver"
  end

  def exercise(port)
    @sequence = 0
    socket = TCPSocket.new("127.0.0.1", port)
    stream = socket
    responses = {}
    responses[:options] = request(stream, "OPTIONS")
    responses[:unknown] = request(stream, "UNKNOWN")
    responses[:record] = request(stream, "RECORD")
    responses[:unimplemented_get] = request(stream, "GET", "/unknown")
    responses[:unimplemented_post] = request(stream, "POST", "/unknown")
    responses[:flush_without_principal] = request(stream, "FLUSH", headers: {"RTP-Info" => "seq=10;rtptime=127"})
    responses[:setrate] = request(stream, "SETRATE")
    responses[:setpeers] = request(stream, "SETPEERS")
    responses[:setpeersx] = request(stream, "SETPEERSX")
    responses[:info_first] = normalized_info(request(stream, "GET", "/info", plist: {"qualifier" => ["txtAirPlay"]}))
    responses[:info_second] = normalized_info(request(stream, "GET", "/info"))
    responses[:info_invalid_qualifier] = request(stream, "GET", "/info", plist: {})
    responses[:get_volume] = request(stream, "GET_PARAMETER", body: "volume\r\n")
    responses[:set_volume] = request(stream, "SET_PARAMETER", body: "volume: -12.375garbage\r\n", headers: {"Content-Type" => "text/parameters"})
    responses[:get_remembered_volume] = request(stream, "GET_PARAMETER", body: "volume\r\n")
    responses[:metadata_invalid] = request(stream, "SET_PARAMETER", body: "tag!", headers: {"Content-Type" => "application/x-dmap-tagged"})
    responses[:metadata_valid] = request(stream, "SET_PARAMETER", body: "mlit" + [8].pack("N") + "minm" + [0].pack("N"), headers: {"Content-Type" => "application/x-dmap-tagged"})
    responses[:feedback_idle] = request(stream, "POST", "/feedback")
    responses[:configure] = decoded_plist(request(stream, "POST", "/configure", plist: {"ConfigurationDictionary" => {"Enable_HK_Access_Control" => true}}))
    responses[:info_configured] = normalized_info(request(stream, "GET", "/info"))
    responses[:configure_disable] = decoded_plist(request(stream, "POST", "/configure", plist: {"ConfigurationDictionary" => {"Enable_HK_Access_Control" => false}}))
    responses[:command] = request(stream, "POST", "/command")
    responses[:audio_mode] = request(stream, "POST", "/audioMode")
    responses[:pin_start] = request(stream, "POST", "/pair-pin-start")
    responses[:fairplay_mode] = request(stream, "POST", "/fp-setup", body: "FPLY".b + [3, 1, 1, 0, 0, 0, 0, 3, 0, 0, 2].pack("C*"))
    responses[:fairplay_suffix] = request(stream, "POST", "/fp-setup", body: "FPLY".b + [3, 1, 3, 0].pack("C*") + "x".b * 20)
    responses[:ntp_rejected] = request(stream, "SETUP", plist: {"timingProtocol" => "NTP"})

    pairing = Pairing::SetupClient.new(device_id: "reference-controller", transient: true)
    outgoing = pairing.start
    stage = 1
    while outgoing
      reply = request(stream, "POST", "/pair-setup", body: outgoing)
      responses["pair_setup_#{stage}".to_sym] = reply.reject { |key, _| key == :body }
      outgoing = pairing.advance(reply.fetch(:body))
      stage += 1
    end
    secret = pairing.result.shared_secret
    stream = Pairing::EncryptedStream.new(socket, cipher: Pairing::ChannelCipher.new(secret: secret, role: :client, channel: :control))
    setup = decoded_plist(request(stream, "SETUP", plist: {"timingProtocol" => "PTP", "timingPeerInfo" => {"Addresses" => ["127.0.0.1"]},
                                                           "groupUUID" => "reference-group", "groupContainsGroupLeader" => true}))
    event_port = setup.fetch(:body).fetch("eventPort")
    responses[:setup_initial] = normalize_ports(setup)
    event_socket = TCPSocket.new("127.0.0.1", event_port)
    event_stream = Pairing::EncryptedStream.new(event_socket, cipher: Pairing::ChannelCipher.new(secret: secret, role: :client, channel: :event))
    event = read_message(event_stream)
    event_info = Plist.load(event.fetch(:body))
    event_info["value"] = normalize_info_value(event_info.fetch("value"))
    responses[:update_info] = event.merge(body: event_info)
    event_stream.write("RTSP/1.0 200 OK\r\nContent-Length: 0\r\n\r\n")
    responses[:setup_stream] = normalize_ports(decoded_plist(request(stream, "SETUP", plist: {"streams" => [{"type" => 96, "shk" => "k".b * 32,
                                                                                                             "sr" => 44100, "spf" => 352}]})))
    responses[:feedback_playing] = decoded_plist(request(stream, "POST", "/feedback"))
    responses[:flush_playing] = request(stream, "FLUSH", headers: {"RTP-Info" => "rtptime=4294967295"})
    responses[:flush_buffered] = request(stream, "FLUSHBUFFERED", plist: {"flushUntilSeq" => 10, "flushUntilTS" => 1000})
    responses[:rate_anchor] = request(stream, "SETRATEANCHORTI", plist: {"networkTimeSecs" => 3, "networkTimeFrac" => 1 << 63,
                                                                        "networkTimeTimelineID" => 1, "rtpTime" => 1000, "rate" => 0})
    responses[:teardown_stream] = request(stream, "TEARDOWN", plist: {"streams" => []})
    responses[:teardown_connection] = request(stream, "TEARDOWN", plist: {})
    responses
  ensure
    event_socket&.close
    socket&.close
  end

  private

  def request(stream, method, path = "/", body: "".b, plist: nil, headers: {})
    @sequence += 1
    if plist
      body = Plist.dump(plist)
      headers = headers.merge("Content-Type" => "application/x-apple-binary-plist")
    end
    packet = "#{method} #{path} RTSP/1.0\r\nCSeq: #{@sequence}\r\n".b
    headers.each { |name, value| packet << "#{name}: #{value}\r\n" }
    stream.write(packet + "Content-Length: #{body.bytesize}\r\n\r\n".b + body)
    read_message(stream)
  end

  def read_message(stream)
    Timeout.timeout(5) do
      header = +"".b
      header << stream.readpartial(1) until header.end_with?("\r\n\r\n")
      first, *lines = header.split("\r\n")
      headers = lines.to_h { |line| line.split(": ", 2) }
      length = Integer(headers.delete("Content-Length"))
      body = +"".b
      body << stream.readpartial(length - body.bytesize) until body.bytesize == length
      {first: first, headers: headers, body: body}
    end
  end

  def decoded_plist(response)
    response.merge(body: Plist.load(response.fetch(:body)))
  end

  def normalized_info(response)
    result = decoded_plist(response)
    result.merge(body: normalize_info_value(result.fetch(:body)))
  end

  def normalize_info_value(info)
    txt = info.fetch("txtAirPlay")
    entries = []
    offset = 0
    while offset < txt.bytesize
      length = txt.getbyte(offset)
      entry = txt.byteslice(offset + 1, length)
      entries << (entry.start_with?("pgid=") ? "pgid=<random>" : entry)
      offset += length + 1
    end
    info.merge("senderAddress" => "127.0.0.1:<port>", "txtAirPlay" => entries)
  end

  def normalize_ports(response)
    result = response.fetch(:body)
    result["eventPort"] = :assigned if result.fetch("eventPort", 0).positive?
    result["streams"]&.each do |stream|
      %w[dataPort controlPort].each { |field| stream[field] = :assigned if stream.fetch(field, 0).positive? }
    end
    response.merge(body: result)
  end
end

ReferenceRtspCheck.new(*ARGV.map { |value| Integer(value) }).run if $PROGRAM_NAME == __FILE__
