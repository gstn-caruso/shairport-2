require "minitest/autorun"
require "shairport2/protocol/rtsp/request_reader"

class RtspRequestReaderTest < Minitest::Test
  RTSP = Shairport2::Protocol::RTSP

  class Input
    attr_reader :sizes

    def initialize(*fragments, error: EOFError)
      @fragments = fragments.map(&:b)
      @error = error
      @sizes = []
    end

    def readpartial(size)
      @sizes << size
      raise @error if @fragments.empty?

      fragment = @fragments.first
      part = fragment.slice!(0, size)
      @fragments.shift if fragment.empty?
      part
    end
  end

  def test_request_reader_preserves_two_coalesced_requests
    input = Input.new("OPTIONS /first RTSP/1.0\r\nCSeq: 1\r\n\r\nGET /second RTSP/1.0\r\n\r\n")
    reader = RTSP::RequestReader.new(input)

    first = reader.read
    assert_equal :success, first.status
    assert_equal "OPTIONS", first.message.method
    assert_equal "/first", first.message.path
    assert_equal "1", first.message.header("CSeq")
    assert_empty first.message.body
    second = reader.read
    assert_equal :success, second.status
    assert_equal "GET", second.message.method
    assert_equal "/second", second.message.path
    assert_equal [4096], input.sizes
    assert_equal :channel_closed, reader.read.status
  end

  def test_fragmented_headers_and_body_read_only_missing_bytes
    input = Input.new("POST /feed", "back RTSP/1.0\r\nContent-Length: 4\r\n\r\nA", "B", "\0D".b)
    result = RTSP::RequestReader.new(input).read

    assert_equal :success, result.status
    assert_equal "/feedback", result.message.path
    assert_equal "AB\0D".b, result.message.body
    assert_equal [4096, 4086, 3, 2], input.sizes
  end

  def test_split_carriage_returns_preserve_binary_body_and_next_requests
    input = Input.new("POST /feedback RTSP/1.0\r", "\nContent-Length: 3\r\n\r", "\nA\0".b,
                      "BOPTIONS /next RTSP/1.0\r\n\r\nPOST /last RTSP/1.0\r\nContent-Length: 2\r\n\r\nCD")
    reader = RTSP::RequestReader.new(input)

    assert_equal "A\0B".b, reader.read.message.body
    assert_equal "/next", reader.read.message.path
    assert_equal "CD", reader.read.message.body
    assert_equal :channel_closed, reader.read.status
  end

  def test_split_empty_body_terminator_is_not_the_next_request
    reader = RTSP::RequestReader.new(Input.new("OPTIONS /first RTSP/1.0\r\n\r", "\nGET /second RTSP/1.0\r\n\r\n"))

    assert_equal "/first", reader.read.message.path
    assert_equal "/second", reader.read.message.path
  end

  def test_request_reader_rejects_invalid_headers_and_negative_length_followed_by_non_header
    ["OPTIONS /info RTSP/1.0\r\nBroken:header\r\n", "POST /feedback RTSP/1.0\r\nContent-Length: -1\r\n\r\nNotAHeader\r\n",
     "OPTIONS /info HTTP/2.0\r\n\r\n", "POST /feedback RTSP/1.0\r\nContent-Length: 2147483648\r\n\r\n"].each do |packet|
      result = RTSP::RequestReader.new(Input.new(packet)).read
      assert_equal :bad_packet, result.status
      assert_nil result.message
      assert_equal :headers, result.phase
    end
  end

  def test_header_overflow_ignores_content_length_and_retains_first_duplicate
    packet = "  OPTIONS  /info HTTP/1.1\r\nCSeq: first\r\ncseq: second\r\n" + "Other: value\r\n" * 14 + "Content-Length: 42\r\n\r\n"
    request = RTSP::RequestReader.new(Input.new(packet)).read.message

    assert_equal "first", request.header("CSeq")
    assert_equal 16, request.headers.entries.size
    assert_nil request.header("Content-Length")
    assert_empty request.body
  end

  def test_larger_body_reads_declared_missing_length_without_losing_bytes
    input = Input.new("POST /feedback RTSP/1.0\r\nContent-Length: 5000\r\n\r\n", "X" * 5000)
    result = RTSP::RequestReader.new(input).read

    assert_equal "X" * 5000, result.message.body
    assert_equal [4096, 5000], input.sizes
  end

  def test_transport_failures_distinguish_eof_timeout_read_error_and_phase
    { EOFError => :channel_closed, Errno::ETIMEDOUT => :shutdown, Errno::EAGAIN => :read_error,
      NoMemoryError => :allocation_failure }.each do |error, status|
      reader = RTSP::RequestReader.new(Input.new(error: error))
      result = reader.read
      assert_equal status, result.status
      assert_equal :headers, result.phase
      assert_nil result.message
      reader = RTSP::RequestReader.new(Input.new("POST /feedback RTSP/1.0\r\nContent-Length: 3\r\n\r\nA", error: error))
      result = reader.read
      assert_equal status, result.status
      assert_equal :body, result.phase
      assert_nil result.message
    end
  end

  def test_stall_warning_uses_strict_threshold_once_before_body_reads
    input = Input.new("POST /feedback RTSP/1.0\r\nContent-Length: 3\r\n\r\n", "A", "B", "C")
    times = [0, 15_000_000_000, 15_000_000_001]
    warnings = []
    reader = RTSP::RequestReader.new(input, clock: -> { times.shift || 16_000_000_000 }, stalled: -> { warnings << input.sizes.size })

    assert_equal "ABC", reader.read.message.body
    assert_equal [2], warnings
  end

  def test_stopped_reader_returns_shutdown_before_reading
    input = Input.new("OPTIONS /info RTSP/1.0\r\n\r\n")
    result = RTSP::RequestReader.new(input, stopped: -> { true }).read

    assert_equal :shutdown, result.status
    assert_empty input.sizes
  end

  def test_encrypted_transition_transfers_buffered_bytes_to_the_next_transport
    ciphertext = "\x03\x00\x11\x22\x33".b
    reader = RTSP::RequestReader.new(Input.new("POST /pair-setup RTSP/1.0\r\nContent-Length: 1\r\n\r\nA".b + ciphertext))

    assert_equal "A", reader.read.message.body
    assert_equal ciphertext, reader.take_buffered_bytes
    assert_empty reader.take_buffered_bytes
  end
end
