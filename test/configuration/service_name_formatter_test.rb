require "minitest/autorun"
require "shairport2"

class ServiceNameFormatterTest < Minitest::Test
  def test_default_removes_only_the_last_hostname_component_and_capitalizes_ascii
    formatter = Shairport2::ServiceNameFormatter.new(
      hostname: "music.room.local", package_version: "7.1.0", detailed_version: "reference"
    )

    assert_equal "Music.room", formatter.format
  end

  def test_repeated_tokens_expand_using_owned_hostname_and_version_values
    hostname = +"receiver.local"
    package = +"7.1.0"
    detail = +"reference"
    formatter = Shairport2::ServiceNameFormatter.new(
      hostname: hostname, package_version: package, detailed_version: detail
    )
    hostname.replace("other")
    package.replace("other")
    detail.replace("other")

    assert_equal "receiver/Receiver/receiver/7.1.0/reference/7.1.0", formatter.format("%h/%H/%h/%v/%V/%v")
  end

  def test_token_replacement_processes_inserted_values_only_in_later_passes
    formatter = Shairport2::ServiceNameFormatter.new(
      hostname: "%H-%v.local", package_version: "version", detailed_version: "detailed"
    )

    assert_equal "%H-version-version", formatter.format("%h")
  end

  def test_service_name_limit_is_fifty_bytes_without_splitting_utf8
    formatter = Shairport2::ServiceNameFormatter.new(
      hostname: "receiver.local", package_version: "7.1.0", detailed_version: "reference"
    )

    assert_equal "a" * 50, formatter.format("a" * 50)
    assert_equal "a" * 47 + "...", formatter.format("a" * 51)
    assert_equal "a" * 46 + "...", formatter.format("a" * 46 + "€bbbb")
    assert_equal "a" * 46 + "...", formatter.format("a" * 46 + "🎵bb")
  end

  def test_unknown_tokens_and_empty_patterns_are_preserved
    formatter = Shairport2::ServiceNameFormatter.new(
      hostname: "7receiver", package_version: "7.1.0", detailed_version: "reference"
    )

    assert_equal "7receiver", formatter.format
    assert_equal "", formatter.format("")
    assert_equal "%unknown", formatter.format("%unknown")
    assert_equal "", Shairport2::ServiceNameFormatter.new(
      hostname: "", package_version: "", detailed_version: ""
    ).format
  end
end
