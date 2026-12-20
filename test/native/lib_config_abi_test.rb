require "minitest/autorun"
require "open3"
require "tmpdir"
require "shairport2"
require "shairport2/native/lib_config"

class LibConfigAbiTest < Minitest::Test
  LibConfig = Shairport2::Native::LibConfig

  def test_layout_and_type_constants_match_installed_libconfig_headers
    expressions = { "sizeof(config_t)" => LibConfig::Config.size }
    LibConfig::Config.members.each do |member|
      expressions["offsetof(config_t, #{member})"] = LibConfig::Config.offset_of(member)
    end
    LibConfig::SettingHeader.members.each do |member|
      expressions["offsetof(config_setting_t, #{member})"] = LibConfig::SettingHeader.offset_of(member)
    end
    LibConfig::TYPES.each do |number, type|
      expressions["CONFIG_TYPE_#{type.to_s.upcase}"] = number
    end
    expressions["CONFIG_ERR_FILE_IO"] = LibConfig::FILE_IO_ERROR

    statements = expressions.keys.map { |expression| %Q{printf("%zu\\n", (size_t)#{expression});} }
    source = <<~C
      #include <stddef.h>
      #include <stdio.h>
      #include <libconfig.h>
      int main(void) {
        #{statements.join("\n  ")}
        return 0;
      }
    C

    Dir.mktmpdir do |directory|
      binary = File.join(directory, "libconfig-abi")
      _, errors, status = Open3.capture3("cc", "-x", "c", "-o", binary, "-", stdin_data: source)
      assert status.success?, errors
      output, errors, status = Open3.capture3(binary)
      assert status.success?, errors

      actual = output.lines.map { |line| Integer(line) }
      assert_equal expressions.size, actual.size
      expressions.each_with_index do |(expression, expected), index|
        assert_equal expected, actual[index], expression
      end
    end
  end
end
