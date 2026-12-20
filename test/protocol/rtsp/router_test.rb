require "minitest/autorun"
require "shairport2/protocol/rtsp/router"

class RtspRouterTest < Minitest::Test
  RTSP = Shairport2::Protocol::RTSP
  Plist = Shairport2::Protocol::AP2::PropertyList
  Reply = Data.define(:status, :body)

  class SessionPort
    attr_reader :calls
    attr_accessor :principal, :client_name

    def initialize
      @calls = []
      @principal = false
    end

    def principal? = @principal
    def suggested_volume = Shairport2::Volume::AirPlayVolume.new(-20)
    def accept_wire_volume(text) = @calls << [:volume, text]
    def flush(timestamp) = @calls << [:flush, timestamp]
    def flush_buffered(**options) = @calls << [:flush_buffered, options]
    def update_anchor(**options) = @calls << [:anchor, options]
    def change_rate(rate) = @calls << [:rate, rate]
    def stop_playback = @calls << [:stop_playback]
    def close_after_response = @calls << [:close_after_response]
    def remember_remote(request) = @calls << [:remote, request.header("DACP-ID"), request.header("Active-Remote")]
    def setup(plist, request)
      @calls << [:setup, plist]
      [200, {"eventPort" => 1234}]
    end
    def pair_setup(body) = Reply.new(200, "setup:".b + body)
    def pair_verify(body) = Reply.new(470, nil)
    def pair_management(operation, body) = "#{operation}:".b + body
    def fairplay_setup(body) = "fairplay:".b + body
  end

  class InformationPort
    attr_reader :calls

    def initialize
      @calls = []
    end

    def info(session) = {"name" => "Receiver"}
    def configure(plist)
      @calls << plist
      {"Enable_HK_Access_Control" => true}
    end
    def feedback = {"streams" => [{"type" => 96, "sr" => 44100.0}]}
  end

  def setup
    @session = SessionPort.new
    @information = InformationPort.new
    @router = RTSP::Router.new(session: @session, information: @information, source_version: "366.0")
  end

  def test_options_default_routes_and_response_headers
    response = dispatch("OPTIONS", headers: {"cseq" => "25"})
    assert_equal 200, response.status
    assert_equal "25", response.header("CSeq")
    assert_equal "AirTunes/366.0", response.header("Server")
    assert_equal "OPTIONS, SETUP, RECORD, FLUSH, FLUSHBUFFERED, TEARDOWN, GET_PARAMETER, SET_PARAMETER, POST, GET, SETPEERS, SETPEERSX, SETRATEANCHORTI, SETRATE", response.header("Public")
    assert_equal "0", dispatch("RECORD").header("Audio-Latency")
    %w[SETRATE UNKNOWN].each { |method| assert_equal 501, dispatch(method).status }
    %w[SETPEERS SETPEERSX].each { |method| assert_equal 200, dispatch(method).status }
    %w[GET POST].each { |method| assert_equal 501, dispatch(method, path: "/unknown").status }
  end

  def test_parameter_dispatch
    response = dispatch("GET_PARAMETER", body: "volume\r\n")
    assert_equal "\r\nvolume: -20.000000\r\n", response.body
    response = dispatch("SET_PARAMETER", body: "volume: -12garbage\r\n", headers: {"Content-Type" => "text/parameters"})
    assert_equal 200, response.status
    assert_equal [[:volume, "-12garbage"]], @session.calls
  end

  def test_flush_is_principal_only_and_uses_unsigned_timestamp
    assert_equal 451, dispatch("FLUSH", headers: {"RTP-Info" => "seq=9;rtptime=15"}).status
    assert_empty @session.calls
    @session.principal = true
    assert_equal 200, dispatch("FLUSH", headers: {"RTP-Info" => "seq=9;rtptime=4294967297;extra=1"}).status
    assert_equal 200, dispatch("FLUSH").status
    assert_equal 200, dispatch("FLUSH", headers: {"RTP-Info" => "rtptime=18446744073709551616"}).status
    assert_equal 200, dispatch("FLUSH", headers: {"RTP-Info" => "rtptime=-18446744073709551617"}).status
    assert_equal [[:flush, 1], [:flush, 0], [:flush, 4294967295], [:flush, 0]], @session.calls
  end

  def test_buffered_flush_and_anchor_conversions
    immediate = {"flushUntilSeq" => 5, "flushUntilTS" => 10}
    deferred = immediate.merge("flushFromSeq" => 2, "flushFromTS" => 3)
    [immediate, deferred].each { |plist| assert_equal 200, dispatch("FLUSHBUFFERED", plist: plist).status }
    assert_equal 200, dispatch("SETRATEANCHORTI", plist: {"networkTimeSecs" => 3, "networkTimeFrac" => 1 << 63, "networkTimeTimelineID" => 42, "rtpTime" => 2**32 + 7, "rate" => 3}).status
    dispatch("SETRATEANCHORTI", plist: {"networkTimeSecs" => 4, "rtpTime" => 9, "rate" => 0})
    assert_equal [[:flush_buffered, {until_sequence: 5, until_timestamp: 10, from_sequence: nil, from_timestamp: nil}],
                  [:flush_buffered, {until_sequence: 5, until_timestamp: 10, from_sequence: 2, from_timestamp: 3}],
                  [:anchor, {clock_id: 42, timestamp: 7, time_ns: 3_500_000_000}], [:rate, 3],
                  [:anchor, {clock_id: nil, timestamp: 9, time_ns: 4_000_000_000}], [:rate, 0]], @session.calls
  end

  def test_setup_and_teardown_plist_dispatch
    assert_equal 501, dispatch("SETUP", body: "broken").status
    response = dispatch("SETUP", plist: {"timingProtocol" => "PTP"})
    assert_equal 200, response.status
    assert_equal({"eventPort" => 1234}, Plist.load(response.body))
    assert_equal "application/x-apple-binary-plist", response.header("Content-Type")
    assert_equal 200, dispatch("TEARDOWN").status
    assert_equal 200, dispatch("TEARDOWN", plist: {"streams" => []}).status
    response = dispatch("TEARDOWN", plist: {})
    assert_equal "close", response.header("Connection")
    assert_equal [[:setup, {"timingProtocol" => "PTP"}], [:stop_playback], [:close_after_response]], @session.calls
  end

  def test_info_two_stages_and_remote_headers
    response = dispatch("GET", path: "/info", plist: {"qualifier" => ["txtAirPlay"]}, headers: {"DACP-ID" => "AA", "Active-Remote" => "1"})
    assert_equal 200, response.status
    assert_equal({"name" => "Receiver"}, Plist.load(response.body))
    assert_equal 400, dispatch("GET", path: "/info", plist: {}).status
    assert_equal 400, dispatch("GET", path: "/info", plist: {"qualifier" => ["binary".b]}).status
    assert_equal 200, dispatch("GET", path: "/info").status
    assert_equal [[:remote, "AA", "1"], [:remote, nil, nil], [:remote, nil, nil]], @session.calls
  end

  def test_post_endpoints
    headers = {"X-Apple-Client-Name" => "Sender"}
    response = dispatch("POST", path: "/pair-setup", body: "sample", headers: headers)
    assert_equal 200, response.status
    assert_equal "setup:sample", response.body
    assert_equal "application/octet-stream", response.header("Content-Type")
    assert_equal "Sender", @session.client_name
    response = dispatch("POST", path: "/pair-verify", body: "sample")
    assert_equal 470, response.status
    assert_nil response.header("Content-Type")
    %w[add remove list].each do |operation|
      response = dispatch("POST", path: "/pair-#{operation}", body: "sample")
      assert_equal "#{operation}:sample", response.body
      assert_equal 200, response.status
    end
    assert_equal "fairplay:sample", dispatch("POST", path: "/fp-setup", body: "sample").body
    %w[pair-pin-start command audioMode].each { |path| assert_equal 200, dispatch("POST", path: "/#{path}").status }
    assert_equal({"streams" => [{"type" => 96, "sr" => 44100.0}]}, Plist.load(dispatch("POST", path: "/feedback").body))
    assert_equal({"Enable_HK_Access_Control" => true}, Plist.load(dispatch("POST", path: "/configure", plist: {}).body))
  end

  private

  def dispatch(method, path: "/", body: "", plist: nil, headers: {})
    fields = RTSP::Headers.new
    headers.each { |name, value| fields.add(name, value) }
    @router.dispatch(RTSP::Request.new(method: method, path: path, body: plist ? Plist.dump(plist) : body, headers: fields))
  end
end
