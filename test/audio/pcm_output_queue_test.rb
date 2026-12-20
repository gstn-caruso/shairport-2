require "minitest/autorun"
require "shairport2/audio/pcm_output_queue"

class PcmOutputQueueTest < Minitest::Test
  Queue = Shairport2::Audio::PcmOutputQueue

  def test_bounded_fifo_wraps
    queue = Queue.new(capacity_frames: 3, bytes_per_frame: 2)
    assert_equal 6, queue.enqueue("12345678")
    assert_equal 0, queue.enqueue("12345678")
    assert_equal "1234", queue.copy_to(4)
    queue.consume(4)
    assert_equal 2, queue.enqueue("78")
    assert_equal "5678", queue.copy_to(4)
    assert_equal 2, queue.occupied_frames
    queue.clear
    assert_equal 0, queue.occupied_frames
  end

  def test_transfers_whole_frames_only
    queue = Queue.new(capacity_frames: 2, bytes_per_frame: 4)
    assert_equal 0, queue.enqueue("")
    assert_equal 4, queue.enqueue("1234567")
    assert_empty queue.copy_to(3)
    queue.consume(3)
    assert_equal 1, queue.occupied_frames
    queue.consume(8)
    assert_equal 0, queue.occupied_frames
  end

  def test_wraparound_copies_binary_bytes_without_changing_the_source
    queue = Queue.new(capacity_frames: 3, bytes_per_frame: 2)
    pcm = "\u00ff\0a\u00fe".freeze
    original = pcm.dup
    assert_equal 6, queue.enqueue(pcm)
    queue.consume(4)
    assert_equal 4, queue.enqueue("\0\xff\x80\x01".b.freeze)
    bytes = queue.copy_to(6)
    assert_equal [0xc3, 0xbe, 0, 0xff, 0x80, 1], bytes.bytes
    assert_equal Encoding::BINARY, bytes.encoding
    assert_equal original, pcm
    assert_equal Encoding::UTF_8, pcm.encoding
  end
end
