require "minitest/autorun"
require "shairport2/protocol/rtsp/message"

class RtspMessageTest < Minitest::Test
  RTSP = Shairport2::Protocol::RTSP

  def test_response_frame_includes_empty_content_length
    response = RTSP::Response.new(status: 200)

    assert_equal "RTSP/1.0 200 OK\r\nContent-Length: 0\r\n\r\n", response.packet
  end

  def test_headers_keep_first_case_insensitive_match_and_limit_duplicates
    headers = RTSP::Headers.new
    assert headers.add("CSeq", "first")
    assert headers.add("cseq", "second")
    14.times { assert headers.add("Other", "value") }
    refute headers.add("Overflow", "ignored")
    assert_equal "first", headers.value("CSEQ")
    assert_nil headers.value("Overflow")
    assert_equal 16, headers.entries.length
  end

  def test_request_owns_binary_body_and_truncates_request_tokens
    body = +"A\0B".b
    headers = RTSP::Headers.new
    headers.add("CSeq", "1")
    request = RTSP::Request.new(method: "M" * 30, path: "/" + "p" * 300, headers: headers, body: body)
    body.replace("changed")
    headers.add("Content-Length", "2")

    assert_equal "M" * 15, request.method
    assert_equal "/" + "p" * 254, request.path
    assert_equal "A\0B".b, request.body
    assert_equal "1", request.header("cseq")
    assert_nil request.header("Content-Length")
  end

  def test_response_preserves_duplicate_headers_and_binary_body
    response = RTSP::Response.new(status: 200, body: "A\0B".b)
    response.add_header("CSeq", "1")
    response.add_header("CSeq", "2")

    assert_equal "RTSP/1.0 200 OK\r\nCSeq: 1\r\nCSeq: 2\r\nContent-Length: 3\r\n\r\nA\0B".b, response.packet
    assert_equal "RTSP/1.0 999 Unauthorized\r\nContent-Length: 0\r\n\r\n", RTSP::Response.new(status: 999).packet
  end

  def test_response_size_limits_report_the_failed_framing_stage
    response = RTSP::Response.new(status: 200, body: "x" * 4096)
    assert_equal :body_too_long, assert_raises(RTSP::FramingError) { response.packet }.kind
    response = RTSP::Response.new(status: 200)
    response.add_header("X", "x" * 3072)
    assert_equal :headers_too_long, assert_raises(RTSP::FramingError) { response.packet }.kind
    response = RTSP::Response.new(status: 200)
    response.add_header("X", "x" * 3038)
    assert_equal :length_too_long, assert_raises(RTSP::FramingError) { response.packet }.kind
  end
end
