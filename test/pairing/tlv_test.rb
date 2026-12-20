require "minitest/autorun"
require "shairport2/pairing/tlv"

class PairingTlvTest < Minitest::Test
  Tlv = Shairport2::Pairing::Tlv

  def test_empty_separator_and_ordered_values_use_exact_wire_format
    assert_equal "".b, Tlv.new.encode
    message = Tlv.new.add_byte(:state, 2).add(:separator, "").add(:public_key, "\x12\x34")
    expected = [6, 1, 2, 255, 0, 3, 2, 0x12, 0x34].pack("C*")
    assert_equal expected, message.encode
    parsed = Tlv.parse(expected)
    assert_equal "".b, parsed[:separator]
    assert_equal 2, parsed.byte(:state)
    assert_equal "\x12\x34".b, parsed[:public_key]
  end

  def test_long_value_is_fragmented_and_reassembled_as_one_owned_value
    original = "a" * 255 + "b"
    message = Tlv.new.add(:public_key, original)
    original.replace("changed")
    expected = [3, 255].pack("CC") + "a" * 255 + [3, 1].pack("CC") + "b"
    assert_equal expected, message.encode
    parsed = Tlv.parse(expected)
    assert_equal 1, parsed.entries.size
    assert_equal "a" * 255 + "b", parsed[:public_key]
    assert parsed[:public_key].frozen?
  end

  def test_exactly_255_bytes_and_repeated_short_and_empty_values_preserve_entries
    message = Tlv.new.add(:public_key, "a" * 255).add(:public_key, "").add_byte(:state, 2).add_byte(:state, 4)
    parsed = Tlv.parse(message.encode)
    assert_equal message.entries, parsed.entries
    assert_equal 2, parsed.byte(:state)
    assert_equal 255, parsed[:public_key].bytesize
    assert_equal message.encode, parsed.encode
  end

  def test_truncated_later_value_preserves_earlier_complete_values
    message = Tlv.new.add_byte(:method, 0)
    bad = [6, 1, 2, 3, 2, 0x41].pack("C*")
    assert_raises(Tlv::ParseError) { message.parse(bad) }
    assert_equal 2, message.entries.size
    assert_equal 0, message.byte(:method)
    assert_equal 2, message.byte(:state)
    assert_nil message[:public_key]
    assert_raises(Tlv::ParseError) { Tlv.parse("\x06") }
  end

  def test_truncated_continuation_does_not_append_partial_logical_value
    message = Tlv.new
    bytes = [3, 255].pack("CC") + "a" * 255 + [3, 2, 0x41].pack("C*")
    assert_raises(Tlv::ParseError) { message.parse(bytes) }
    assert_empty message.entries
  end
end
