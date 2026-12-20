require "minitest/autorun"
require "shairport2/protocol/rtsp/parameter_handler"

class RtspParameterHandlerTest < Minitest::Test
  RTSP = Shairport2::Protocol::RTSP
  Volume = Shairport2::Volume::AirPlayVolume

  class VolumePort
    attr_reader :accepted

    def initialize
      @level = Volume.new(-12.5)
      @accepted = []
    end

    def suggested_volume
      @level
    end

    def accept_wire_volume(text)
      level = Volume.from_wire_parameter(text)
      @accepted << level
      @level = level
    end
  end

  def setup
    @volume = VolumePort.new
    @handler = RTSP::ParameterHandler.new(@volume)
  end

  def test_get_recognizes_eight_byte_volume_prefix_and_reports_six_decimal_places
    ["volume\r\n", "volumeXX"].each do |body|
      response = RTSP::Response.new
      @handler.get(request("GET_PARAMETER", body), response)
      assert_equal 200, response.status
      assert_equal "\r\nvolume: -12.500000\r\n", response.body
    end
    ["volume", "volume\n", "volume\r\nextra", "otherXXX"].each do |body|
      response = RTSP::Response.new(body: "existing")
      @handler.get(request("GET_PARAMETER", body), response)
      assert_equal 200, response.status
      assert_equal "existing", response.body
    end
  end

  def test_set_applies_volume_parameters_in_order_and_preserves_unknown_lines
    body = "\r\nvolume: -20\rprogress: 0/1/2\n\nunknown\r\nvolume: -10"
    response = RTSP::Response.new
    diagnostics = @handler.set(request("SET_PARAMETER", body, "text/parameters; charset=utf-8"), response)

    assert_equal 200, response.status
    assert_equal :text, diagnostics.content
    assert_equal ["", "", "unknown"], diagnostics.unrecognized_parameters
    assert_equal [Volume.new(-20), Volume.new(-10)], @volume.accepted
  end

  def test_wire_volume_preserves_reference_float_rounding_and_permissive_parsing
    body = "volume: not-a-number\r\nvolume: -15.1234567\r\nvolume: -144.000001\r\nvolume:   -12.5remaining\r\n"
    response = RTSP::Response.new
    @handler.set(request("SET_PARAMETER", body, "text/parameters"), response)

    assert_equal 200, response.status
    assert_equal [0, -15.123456954956055, -144, -12.5], @volume.accepted.map(&:value)
  end

  def test_tagged_metadata_requires_complete_container_and_items
    complete = "mlit".b + [8].pack("N") + "minm".b + [0].pack("N")
    incomplete = "mlit".b + [20].pack("N")
    truncated = "mlit".b + [8].pack("N") + "minm".b + [1].pack("N")
    trailing = "mlit".b + [9].pack("N") + "minm".b + [0].pack("N") + "x"
    [complete, incomplete, truncated, trailing].each do |body|
      response = RTSP::Response.new
      diagnostics = @handler.set(request("SET_PARAMETER", body, "application/x-dmap-tagged; suffix=accepted"), response)
      assert_equal :metadata, diagnostics.content
      assert_equal body == complete ? 200 : 400, response.status
    end
    assert_empty @volume.accepted
  end

  def test_image_unknown_and_missing_content_types_do_not_change_volume
    { "image/jpeg" => :image, "application/unknown" => :unknown, nil => :missing }.each do |type, content|
      response = RTSP::Response.new
      diagnostics = @handler.set(request("SET_PARAMETER", "volume: -10\r\n", type), response)
      assert_equal content, diagnostics.content
      assert_equal 200, response.status
      assert_empty diagnostics.unrecognized_parameters
    end
    assert_empty @volume.accepted
  end

  private

  def request(method, body, content_type = nil)
    headers = RTSP::Headers.new
    headers.add("Content-Type", content_type) if content_type
    RTSP::Request.new(method: method, body: body, headers: headers)
  end
end
