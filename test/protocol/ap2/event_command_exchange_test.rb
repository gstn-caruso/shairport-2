require "minitest/autorun"
require "timeout"
require "shairport2/protocol/ap2/event_command_exchange"

class EventCommandExchangeTest < Minitest::Test
  Exchange = Shairport2::Protocol::AP2::EventCommandExchange

  class Channel
    attr_reader :written, :reads, :closed
    attr_accessor :write_result, :reply

    def initialize
      @reads = 0
      @closed = false
      @reply = "".b
    end

    def write(bytes)
      @written = bytes.dup
      @write_result || bytes.bytesize
    end

    def readpartial(_size)
      @reads += 1
      raise @reply if @reply.is_a?(Exception)

      @reply
    end

    def close = @closed = true
  end

  def setup
    @diagnostics = []
    @exchange = Exchange.new(diagnostic: ->(kind, detail) { @diagnostics << [kind, detail] })
    @channel = Channel.new
  end

  def teardown
    @exchange.close
  end

  def test_missing_channel_and_failed_write_do_not_attempt_read
    assert_equal :not_open, @exchange.post_binary_command("").status
    assert_equal [[:not_open, nil]], @diagnostics
    assert @exchange.attach(@channel)
    @diagnostics.clear
    [-1, 0, 3].each do |count|
      @channel.write_result = count
      result = @exchange.post_binary_command("")
      assert_equal :write_failed, result.status
      assert_equal(-1, result.count)
    end
    assert_equal 0, @channel.reads
    assert_empty @diagnostics
  end

  def test_frames_binary_command_and_owns_full_capacity_reply
    assert @exchange.attach(@channel)
    body = "\x00\xff\x01".b
    @channel.reply = "\xa5".b * 4096
    result = @exchange.post_binary_command(body)
    assert_equal "POST /command RTSP/1.0\r\nContent-Length: 3\r\nContent-Type: application/x-apple-binary-plist\r\n\r\n".b + body, @channel.written
    assert_equal :replied, result.status
    assert_equal 4096, result.count
    assert_equal @channel.reply, result.reply
    @channel.reply.replace("changed")
    assert_equal "\xa5".b * 4096, result.reply
    assert_equal [:written, :read, :reply], @diagnostics.map(&:first)
  end

  def test_read_error_and_eof_keep_distinct_status_and_diagnostic_order
    @exchange.attach(@channel)
    [[IOError.new, :read_failed, -1], [EOFError.new, :closed, 0]].each do |error, status, count|
      @channel.reply = error
      @diagnostics.clear
      result = @exchange.post_binary_command("")
      assert_equal status, result.status
      assert_equal count, result.count
      assert_equal [:written, :read, :closed], @diagnostics.map(&:first)
      assert_equal count, @diagnostics[1][1]
    end
  end

  def test_rejects_additional_channel_and_owns_lifetime
    refute @exchange.attach(nil)
    assert @exchange.attach(@channel)
    other = Channel.new
    refute @exchange.attach(other)
    assert other.closed
    refute @channel.closed
    @exchange.close
    assert @channel.closed
    @exchange.close
    assert_equal :not_open, @exchange.post_binary_command("").status
  end

  def test_serializes_complete_write_read_pairs_and_close_after_exchange
    entered, release, sequence = Queue.new, Queue.new, []
    channel = Object.new
    def channel.close; end
    channel.define_singleton_method(:write) do |bytes|
      sequence << "write#{bytes.byteslice(-1)}"
      bytes.bytesize
    end
    channel.define_singleton_method(:readpartial) do |_|
      entered << true
      release.pop
      sequence << "read"
      "reply"
    end
    @exchange.attach(channel)
    first = Thread.new { @exchange.post_binary_command("1") }
    assert Timeout.timeout(2) { entered.pop }
    second = Thread.new { @exchange.post_binary_command("2") }
    refute second.join(0.02)
    assert_equal ["write1"], sequence
    release << true
    assert first.join(2)
    assert Timeout.timeout(2) { entered.pop }
    closing = Thread.new { @exchange.close }
    refute closing.join(0.02)
    release << true
    assert second.join(2)
    assert closing.join(2)
    assert_equal ["write1", "read", "write2", "read"], sequence
  ensure
    2.times { release << true } if release
    [first, second, closing].compact.each { |thread| thread.join(2) }
  end
end
