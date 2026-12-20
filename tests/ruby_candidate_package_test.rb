#!/usr/bin/env ruby

require "digest"
require "fileutils"
require "open3"
require "optparse"
require "tmpdir"

class CandidatePackageTest
  NAME = "shairport-2-ruby-candidate"
  COMPANION = "shairport-2-nqptp-ruby-candidate"
  SOURCE = File.expand_path("..", __dir__)

  def initialize(root:, prefix:, sysconfdir:, package: nil)
    @root = File.expand_path(root)
    @prefix = prefix
    @sysconfdir = sysconfdir
    @package = File.expand_path(package) if package
    @version = File.read(File.join(SOURCE, "VERSION")).strip
  end

  def verify
    assert_paths
    assert_commands
    assert_services
    assert_deb if @package
    puts "Ruby candidate package contract passed"
  end

  private

  def staged(path) = File.join(@root, path.delete_prefix("/"))

  def assert(condition, message)
    raise message unless condition
  end

  def capture(*command, env: {}, chdir: SOURCE)
    output, error, status = Open3.capture3(env, *command, chdir: chdir)
    assert(status.success?, "Command failed: #{command.join(' ')}\n#{output}\n#{error}")
    output.strip
  end

  def assert_paths
    root = staged("#{@prefix}/lib/#{NAME}")
    assert(File.executable?("#{root}/runtime/bin/ruby"), "Private Ruby runtime is missing")
    assert(File.file?("#{root}/app/lib/shairport2/native/ffmpeg_accessors.so"), "Native accessor is missing")
    assert(File.binread("#{root}/app/Gemfile.lock") == File.binread("#{SOURCE}/Gemfile.lock"), "The application lock changed during installation")
    assert(File.file?("#{root}/app/plists/get_info_response.xml"), "Receiver information template is missing")
    test_gems = Dir.glob("#{root}/app/vendor/bundle/ruby/*/specifications/{minitest,rake,prism}-*.gemspec")
    assert(test_gems.empty?, "Test-only gems are installed in the candidate application")
    assert(File.file?(staged("#{@prefix}/share/doc/#{NAME}/LICENSES")), "Receiver licenses are missing")
    assert(File.file?(staged("#{@prefix}/share/doc/#{NAME}/copyright")), "Package copyright is missing")
    assert(File.file?(staged("#{@prefix}/share/doc/#{NAME}/nqptp/PROVENANCE.md")), "Companion provenance is missing")
    assert(File.file?(staged("#{@prefix}/share/man/man1/#{NAME}.1")), "Candidate manual is missing")
    sample = staged("#{@sysconfdir}/#{NAME}.conf.sample")
    assert(File.binread(sample) == File.binread("#{SOURCE}/scripts/shairport-2.conf"), "Configuration sample changed")
    %w[bin/shairport-2 bin/shairport-2-nqptp lib/systemd/user/shairport-2.service lib/systemd/system/shairport-2-nqptp.service].each do |path|
      assert(!File.exist?(staged("#{@prefix}/#{path}")), "Candidate would replace production path #{path}")
    end
    assert(!File.exist?(staged("#{@sysconfdir}/shairport-2.conf")), "Candidate would replace the user's configuration")
    assert(Dir.glob(staged("#{@sysconfdir}/systemd/**/*.wants/*#{NAME}*")).empty?, "Candidate is enabled at installation")
  end

  def assert_commands
    receiver = staged("#{@prefix}/bin/#{NAME}")
    companion = staged("#{@prefix}/bin/#{COMPANION}")
    Dir.mktmpdir("ruby-candidate-test-") do |directory|
      # A clean PATH and a deliberately unusable user Ruby environment must
      # still resolve exactly the packaged runtime and application gems.
      env = { "PATH" => "/usr/bin:/bin", "RUBYOPT" => "-rnonexistent", "RUBYLIB" => "/nonexistent",
              "GEM_HOME" => "/nonexistent", "GEM_PATH" => "/nonexistent", "HOME" => directory }
      version = capture(receiver, "--version", env: env, chdir: directory)
      assert(version == "#{@version}-AirPlay2-smi10-OpenSSL-Avahi-PulseAudio-sysconfdir:#{@sysconfdir}", "Invalid receiver identity: #{version}")
      version = capture(companion, "--version", env: env, chdir: directory)
      assert(version.include?("#{@version}; NQPTP 1.2.8; Shared Memory Interface smi10"), "Invalid companion identity: #{version}")
      capture(receiver, "--check-config", "--config", staged("#{@sysconfdir}/#{NAME}.conf.sample"), env: env, chdir: directory)
      ruby = staged("#{@prefix}/lib/#{NAME}/runtime/bin/ruby")
      expected = File.read("#{SOURCE}/.ruby-version").strip
      actual = capture(ruby, "-e", "print RUBY_VERSION", env: { "RUBYOPT" => nil, "RUBYLIB" => nil }, chdir: directory)
      assert(actual == expected, "Runtime version #{actual} differs from #{expected}")
    end
  end

  def assert_services
    Dir.mktmpdir("candidate-units-") do |directory|
      { "user" => NAME, "system" => COMPANION }.each do |scope, program|
        unit = File.read(staged("#{@prefix}/lib/systemd/#{scope}/#{program}.service"))
        command = "ExecStart=#{@prefix}/bin/#{program}"
        assert(unit.lines.map(&:strip).include?(command), "Incorrect #{scope} unit command")
        assert(unit.include?("Restart=on-failure"), "Missing restart policy")
        if scope == "system"
          %w[DynamicUser=yes LimitRTPRIO=6 AmbientCapabilities=CAP_NET_BIND_SERVICE CapabilityBoundingSet=CAP_NET_BIND_SERVICE].each do |setting|
            assert(unit.include?(setting), "Missing companion unit setting #{setting}")
          end
        end
        checked = File.join(directory, "#{program}.service")
        File.write(checked, unit.sub(command, "ExecStart=#{staged("#{@prefix}/bin/#{program}")}"))
        capture("systemd-analyze", "verify", "--man=no", checked)
      end
    end
  end

  def assert_deb
    ruby = staged("#{@prefix}/lib/#{NAME}/runtime/bin/ruby")
    env = { "RUBYOPT" => nil, "RUBYLIB" => nil, "RUBY_YJIT_ENABLE" => nil, "RUBY_ZJIT_ENABLE" => nil }
    mode = capture(ruby, "-e", "print defined?(RubyVM::YJIT) && !RubyVM::YJIT.enabled? && !defined?(RubyVM::ZJIT)", env: env)
    assert(mode == "true", "The private Ruby must support optional YJIT and default to the interpreter")
    mode = capture(ruby, "-e", "print RubyVM::YJIT.enabled?", env: env.merge("RUBY_YJIT_ENABLE" => "1"))
    assert(mode == "true", "The packaged runtime could not enable YJIT")

    %w[Package Version Architecture].zip([NAME, @version, "amd64"]).each do |field, expected|
      assert(capture("dpkg-deb", "-f", @package, field) == expected, "Incorrect Debian metadata #{field}")
    end
    assert(capture("dpkg-deb", "-f", @package, "Installed-Size").to_i.positive?, "Missing Debian installed size")
    dependencies = capture("dpkg-deb", "-f", @package, "Depends")
    %w[libconfig11 libplist-2.0-4 libpulse0 libatomic1 libavcodec62 libavutil60 libswresample6 avahi-daemon systemd].each do |name|
      assert(dependencies.match?(/(?:\A|, )#{Regexp.escape(name)}(?:[ ,(]|\z)/), "Missing native dependency #{name}")
    end
    assert(dependencies.include?("pulseaudio | pipewire-pulse"), "Missing PulseAudio-compatible server dependency")
    dependency_names = dependencies.split(", ").map { |dependency| dependency.split(/[ (]/, 2).first }
    assert(dependency_names.none? { |name| name.start_with?("ruby", "libruby") }, "The package depends on a system Ruby")
    assert(dependency_names.none? { |name| %w[rustc cargo].include?(name) }, "The package depends on a build-time Rust compiler")
    licenses = staged("#{@prefix}/lib/#{NAME}/runtime/share/doc/ruby")
    assert(%w[COPYING BSDL RUST-LICENSES].all? { |name| File.file?("#{licenses}/#{name}") }, "Private Ruby and YJIT licenses are missing")
    digest = File.read("#{@package}.sha256")
    expected = "#{Digest::SHA256.file(@package).hexdigest}  #{File.basename(@package)}\n"
    assert(digest == expected, "Package checksum mismatch")
    Dir.mktmpdir("candidate-control-") do |directory|
      capture("dpkg-deb", "-e", @package, directory)
      %w[preinst postinst prerm postrm conffiles].each do |name|
        assert(!File.exist?("#{directory}/#{name}"), "Unexpected package activation or configuration hook #{name}")
      end
    end
  end
end

options = { prefix: "/usr" }
parser = OptionParser.new do |opts|
  opts.banner = "Usage: #{File.basename($PROGRAM_NAME)} --root DIRECTORY [--prefix PREFIX] [--sysconfdir DIRECTORY] [--package FILE]"
  opts.on("--root DIRECTORY") { |value| options[:root] = value }
  opts.on("--prefix PREFIX") { |value| options[:prefix] = value }
  opts.on("--sysconfdir DIRECTORY") { |value| options[:sysconfdir] = value }
  opts.on("--package FILE") { |value| options[:package] = value }
end
parser.parse!
abort parser.to_s unless options[:root] && ARGV.empty?
options[:prefix] = File.expand_path(options[:prefix])
options[:sysconfdir] ||= options[:prefix] == "/usr" ? "/etc" : File.join(options[:prefix], "etc")
CandidatePackageTest.new(**options).verify
