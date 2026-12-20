require "minitest/autorun"
require "digest"
require "shairport2/pairing/fair_play_setup"

class FairPlaySetupTest < Minitest::Test
  Setup = Shairport2::Pairing::FairPlaySetup

  def test_four_first_stage_canned_responses_preserve_reference_bytes
    expected = %w[
      8e1a11ea61e4c397f30480910786893aaebb5bff59bf2074db9d7e84fda49dbc
      e3730ce34481b93312c97ecbebe5b2128ee16a8e4d0140e89904ac9ff7509df3
      c6ab6f9488d29f4c7ec395981cdd12f14a5fa5c51ce61ae6ce43c570f7eae989
      8c53e03e2a08e23558e48287851d1cf39297039a7a60bf906a582e22c92f826b
    ]
    expected.each_with_index do |digest, mode|
      request = "FPLY\x03\x01\x01".b + "\0" * 7 + [mode].pack("C")
      response = Setup.respond(request)
      assert_equal 142, response.bytesize
      assert_equal digest, Digest::SHA256.hexdigest(response)
    end
  end

  def test_second_stage_copies_final_twenty_bytes_and_short_or_unknown_requests_do_not_read_outside_body
    suffix = (1..20).to_a.pack("C*")
    request = "FPLY\x03\x01\x03".b + suffix
    assert_equal "FPLY\x03\x01\x04\x00\x00\x00\x00\x14".b + suffix, Setup.respond(request)
    assert_nil Setup.respond("FPLY\x03\x01\x01")
    assert_nil Setup.respond("FPLY\x03\x01\x03")
    assert_nil Setup.respond("FPLY\x03\x01\x05")
    assert_nil Setup.respond("FPLY\x03\x01\x01".b + "\0" * 7 + "\x04")
  end
end
