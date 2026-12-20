require "minitest/autorun"
require "open3"
require "shairport2/protocol/ap2/property_list"

class PropertyListTest < Minitest::Test
  Plist = Shairport2::Protocol::AP2::PropertyList

  def test_binary_and_xml_round_trip_airplay_data_types
    values = {
      "type" => 103,
      "stream" => [true, false, 44_100.0, "Música", "\0\xff".b],
      "timeline" => (1 << 64) - 1,
      "signed" => -(1 << 63),
      "empty_data" => "".b,
      "empty_text" => ""
    }
    [:binary, :xml].each do |format|
      encoded = Plist.dump(values, format: format)
      assert encoded.start_with?(format == :binary ? "bplist00" : "<?xml")
      decoded = Plist.load(encoded)
      assert_equal values, decoded
      assert_equal Encoding::BINARY, decoded.fetch("stream").last.encoding
      assert_equal Encoding::UTF_8, decoded.fetch("stream")[3].encoding
      assert_equal Encoding::BINARY, decoded.fetch("empty_data").encoding
      assert_equal Encoding::UTF_8, decoded.fetch("empty_text").encoding
    end
  end

  def test_info_response_template_matches_reference_native_binary_exactly
    template = File.binread("plists/get_info_response.xml")
    expected, error, status = Open3.capture3("plistutil", "-f", "bin", stdin_data: template, binmode: true)
    assert status.success?, error
    decoded = Plist.load(template)
    assert_equal "1.1", decoded.fetch("protocolVersion")
    assert_equal false, decoded.fetch("playbackCapabilities").fetch("supportsInterstitials")
    assert_equal decoded, Plist.load(expected)
    assert_equal expected, Plist.dump(decoded)
  end

  def test_binary_retains_uid_null_and_fractional_date_types
    value = { "uid" => Plist::UID.new(123), "null" => nil,
      "date" => Time.utc(2026, 12, 20, 12, 34, 56, 125_000) }
    assert_equal value, Plist.load(Plist.dump(value))
  end

  def test_malformed_input_and_unserializable_values_fail_without_poisoning_later_calls
    assert_raises(Plist::ParseError) { Plist.load("bplist00\0") }
    assert_raises(Plist::ParseError) { Plist.load("") }
    assert_raises(Plist::SerializationError) { Plist.dump("NUL\0text") }
    assert_raises(Plist::SerializationError) { Plist.dump({ "valid" => true, "invalid" => Object.new }) }
    assert_raises(Plist::SerializationError) { Plist.dump(1 << 64) }
    cyclic = []
    cyclic << cyclic
    assert_raises(Plist::SerializationError) { Plist.dump(cyclic) }
    assert_equal({ "valid" => true }, Plist.load(Plist.dump({ "valid" => true })))
  end

  def test_node_type_constants_match_installed_headers
    native = Shairport2::Native::LibPlist
    expressions = native::NODE_TYPES.values.map { |type| "PLIST_#{type == :integer ? 'INT' : type.to_s.upcase}" }
    source = <<~C
      #include <plist/plist.h>
      #include <stdio.h>
      int main(void) {
        #{expressions.map { |name| %Q{printf("%d\\n", #{name});} }.join("\n")}
      }
    C
    require "tmpdir"
    Dir.mktmpdir do |dir|
      binary = File.join(dir, "abi")
      _, error, status = Open3.capture3("cc", "-x", "c", "-o", binary, "-", stdin_data: source)
      assert status.success?, error
      output, error, status = Open3.capture3(binary)
      assert status.success?, error
      assert_equal native::NODE_TYPES.keys, output.lines.map { |line| Integer(line) }
    end
  end
end
