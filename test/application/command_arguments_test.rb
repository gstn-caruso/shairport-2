require "minitest/autorun"
require "shairport2"

class CommandArgumentsTest < Minitest::Test
  def test_popt_quoting_and_escaping_semantics
    cases = {
      %q{/bin/echo "a b" 'c d'} => ["/bin/echo", "a b", "c d"],
      %q{/bin/echo "" '' x} => ["/bin/echo", "x"],
      %q{/bin/echo a\ b c\td} => ["/bin/echo", "a b", "ctd"],
      %q{/bin/echo "a\nb" "a\$b"} => ["/bin/echo", 'a\nb', 'a\$b'],
      %q{/bin/echo 'a\b' "a\"b"} => ["/bin/echo", 'a\b', 'a"b'],
      %q{/bin/echo foo#bar '#comment'} => ["/bin/echo", "foo#bar", "#comment"],
      %q{/bin/echo "abc} => ["/bin/echo", "abc"],
      %q{/bin/echo a"b c"d} => ["/bin/echo", "ab cd"]
    }
    cases.each do |command, arguments|
      assert_equal arguments, Shairport2::CommandArguments.parse(command), command
    end
  end

  def test_missing_executable_and_dangling_escape_are_rejected
    ["", " ", "/bin/echo foo\\"].each do |command|
      assert_raises(ArgumentError) { Shairport2::CommandArguments.parse(command) }
    end
  end
end
