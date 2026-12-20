#!/usr/bin/env ruby

require "digest"
require "fileutils"
require "find"
require "open3"
require "optparse"
require "rbconfig"
require "shellwords"
require "tmpdir"

class RubyCandidatePackage
  NAME = "shairport-2-ruby-candidate".freeze
  COMPANION = "shairport-2-nqptp-ruby-candidate".freeze
  SOURCE = File.expand_path("..", __dir__).freeze
  VERSION = File.read(File.join(SOURCE, "VERSION")).strip.freeze
  RUBY_VERSION_PIN = File.read(File.join(SOURCE, ".ruby-version")).strip.freeze
  TARGET_DEPENDENCIES = [
    "libconfig11", "libplist-2.0-4", "libpulse0", "libatomic1", "libavcodec62", "libavutil60", "libswresample6",
    "avahi-daemon", "systemd", "pulseaudio | pipewire-pulse", "ca-certificates"
  ].freeze
  MAINTAINER = "https://github.com/gstn-caruso/shairport-2/issues".freeze

  def initialize(stage:, runtime:, prefix:, sysconfdir:, offline:, package_directory: nil)
    @stage = File.expand_path(stage)
    @runtime = File.expand_path(runtime)
    @prefix = File.expand_path(prefix)
    @sysconfdir = File.expand_path(sysconfdir)
    @offline = offline
    @package_directory = File.expand_path(package_directory) if package_directory
    @private = staged(File.join(@prefix, "lib", NAME))
    @app = File.join(@private, "app")
    @private_runtime = File.join(@private, "runtime")
  end

  def build
    validate_environment
    create_stage
    install_runtime
    install_application
    install_gems
    install_entry_points
    install_service_units
    install_documentation
    verify_commands
    build_deb if @package_directory
    puts "Ruby candidate staged at #{@stage}"
  end

  private

  def staged(path) = File.join(@stage, path.delete_prefix("/"))

  def run(*command, env: {}, chdir: SOURCE)
    puts "+ #{command.join(' ')}"
    raise "Command failed: #{command.join(' ')}" unless system(env, *command, chdir: chdir)
  end

  def capture(*command, env: {}, chdir: SOURCE)
    output, error, status = Open3.capture3(env, *command, chdir: chdir)
    raise "Command failed: #{command.join(' ')}\n#{error}" unless status.success?

    warn error unless error.empty?
    output.strip
  end

  def runtime_env(root = @runtime)
    {
      "PATH" => "#{root}/bin:#{ENV.fetch('PATH')}", "LD_LIBRARY_PATH" => File.join(root, "lib"),
      "RUBYOPT" => nil, "RUBYLIB" => nil, "GEM_HOME" => nil, "GEM_PATH" => nil
    }
  end

  def validate_environment
    raise "Ruby #{RUBY_VERSION_PIN} is required" unless RUBY_VERSION == RUBY_VERSION_PIN

    actual = capture(File.join(@runtime, "bin/ruby"), "-e", "print RUBY_VERSION", env: runtime_env)
    raise "Runtime Ruby #{actual} does not match #{RUBY_VERSION_PIN}" unless actual == RUBY_VERSION_PIN

    expected_bundler = File.read(File.join(SOURCE, "Gemfile.lock"))[/BUNDLED WITH\s+(\S+)/, 1]
    actual_bundler = capture(File.join(@runtime, "bin/ruby"), "-rbundler", "-e", "print Bundler::VERSION", env: runtime_env)
    raise "Runtime Bundler #{actual_bundler} does not match #{expected_bundler}" unless actual_bundler == expected_bundler

    if @package_directory
      system_info = File.read("/etc/os-release")
      unless system_info.match?(/^ID=ubuntu$/) && system_info.match?(/^VERSION_ID="?26\.04"?$/) && capture("dpkg", "--print-architecture") == "amd64"
        raise "Build the Debian candidate on Ubuntu 26.04 AMD64; staging without --deb is supported on other Linux development systems"
      end
      raise "Debian package paths require --prefix /usr --sysconfdir /etc" unless @prefix == "/usr" && @sysconfdir == "/etc"
      if @package_directory == @stage || @package_directory.start_with?("#{@stage}/")
        raise "Package output must be outside the staged package tree"
      end
    end
    accessor = File.join(SOURCE, "lib/shairport2/native/ffmpeg_accessors.so")
    raise "Build the native accessor with bundle exec rake native before staging" unless File.file?(accessor)
  end

  def create_stage
    if File.exist?(@stage) && !Dir.empty?(@stage)
      raise "Staging directory must be empty: #{@stage}"
    end
    FileUtils.mkdir_p(@app)
    FileUtils.mkdir_p(@private_runtime)
  end

  def install_runtime
    ruby_api = RbConfig::CONFIG.fetch("ruby_version")
    copy(File.join(@runtime, "bin/ruby"), File.join(@private_runtime, "bin/ruby"))
    copy_tree(File.join(@runtime, "lib/ruby", ruby_api), File.join(@private_runtime, "lib/ruby", ruby_api))
    # Include only the runtime's standard/default gem specifications; application
    # dependencies are installed from the committed lock separately.
    gem_dir = File.join(@runtime, "lib/ruby/gems", ruby_api)
    packaged_gems = File.join(@private_runtime, "lib/ruby/gems", ruby_api)
    defaults = File.join(gem_dir, "specifications/default")
    copy_tree(defaults, File.join(packaged_gems, "specifications/default"))
    Dir.glob(File.join(defaults, "*.gemspec")).each do |specification|
      name = File.basename(specification, ".gemspec")
      source = File.join(gem_dir, "gems", name)
      copy_tree(source, File.join(packaged_gems, "gems", name)) if File.directory?(source)
    end
    Dir.glob(File.join(@runtime, "lib/libruby.so*")).each do |library|
      FileUtils.cp_r(library, File.join(@private_runtime, "lib"), preserve: true)
    end
    licenses = File.join(@runtime, "share/doc/ruby")
    if @package_directory && !%w[COPYING BSDL].all? { |name| File.file?(File.join(licenses, name)) }
      raise "The private Ruby runtime must include its source distribution licenses"
    end
    copy_tree(licenses, File.join(@private_runtime, "share/doc/ruby")) if File.directory?(licenses)
  end

  def install_application
    %w[VERSION .ruby-version Gemfile Gemfile.lock].each { |name| copy(File.join(SOURCE, name), File.join(@app, name)) }
    %w[bin lib plists].each { |name| copy_tree(File.join(SOURCE, name), File.join(@app, name)) }
  end

  def install_gems
    Dir.mktmpdir("candidate-bundle-") do |bundle_home|
      environment = runtime_env.merge(
        "BUNDLE_GEMFILE" => File.join(@app, "Gemfile"), "BUNDLE_PATH" => File.join(@app, "vendor/bundle"),
        "BUNDLE_FROZEN" => "true", "BUNDLE_WITHOUT" => "test", "BUNDLE_DISABLE_SHARED_GEMS" => "true",
        "BUNDLE_APP_CONFIG" => File.join(bundle_home, "app"), "BUNDLE_USER_HOME" => bundle_home
      )
      if @offline
        environment["BUNDLE_CACHE_PATH"] = File.join(@runtime, "lib/ruby/gems", RbConfig::CONFIG.fetch("ruby_version"), "cache")
      end
      arguments = [File.join(@runtime, "bin/ruby"), "-S", "bundle", "install"]
      arguments << "--local" if @offline
      run(*arguments, env: environment, chdir: @app)
      run(File.join(@runtime, "bin/ruby"), "-S", "bundle", "check", env: environment, chdir: @app)
    end
  end

  def install_entry_points
    { NAME => "shairport-2", COMPANION => "shairport-2-nqptp" }.each do |wrapper, program|
      destination = staged(File.join(@prefix, "bin", wrapper))
      FileUtils.mkdir_p(File.dirname(destination))
      File.write(destination, <<~SH)
        #!/bin/sh
        set -eu
        bin_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
        private=$(CDPATH= cd -- "$bin_dir/../lib/#{NAME}" && pwd)
        app="$private/app"
        runtime="$private/runtime"
        unset RUBYOPT RUBYLIB GEM_HOME GEM_PATH RUBYGEMS_GEMDEPS BUNDLE_BIN_PATH BUNDLE_IGNORE_CONFIG
        export BUNDLE_GEMFILE="$app/Gemfile"
        export BUNDLE_PATH="$app/vendor/bundle"
        export BUNDLE_FROZEN=true BUNDLE_WITHOUT=test BUNDLE_DISABLE_SHARED_GEMS=true
        export BUNDLE_APP_CONFIG="$app/.bundle" BUNDLE_USER_HOME="$app/.bundle-user"
        export SHAIRPORT2_SYSCONFDIR=#{@sysconfdir.shellescape}
        export LD_LIBRARY_PATH="$runtime/lib"
        exec "$runtime/bin/ruby" -rbundler/setup "$app/bin/#{program}" "$@"
      SH
      File.chmod(0o755, destination)
    end
  end

  def install_service_units
    receiver = File.read(File.join(SOURCE, "scripts/shairport-2.user.service"))
      .sub("ExecStart=/usr/local/bin/shairport-2", "ExecStart=#{@prefix}/bin/#{NAME}")
      .sub("Description=shairport-2 ", "Description=shairport-2 Ruby candidate ")
    companion = File.read(File.join(SOURCE, "scripts/shairport-2-nqptp.service.in"))
      .sub("@CMAKE_INSTALL_FULL_BINDIR@/shairport-2-nqptp", "#{@prefix}/bin/#{COMPANION}")
      .sub("Description=shairport-2 ", "Description=shairport-2 Ruby candidate ")
    { "user/#{NAME}.service" => receiver, "system/#{COMPANION}.service" => companion }.each do |path, content|
      destination = staged(File.join(@prefix, "lib/systemd", path))
      FileUtils.mkdir_p(File.dirname(destination))
      File.write(destination, content)
      File.chmod(0o644, destination)
    end
  end

  def install_documentation
    docs = staged(File.join(@prefix, "share/doc", NAME))
    %w[COPYING LICENSES README.md CHANGELOG.md RUBY_MIGRATION.md].each { |name| copy(File.join(SOURCE, name), File.join(docs, name)) }
    notices = File.read(File.join(SOURCE, "LICENSES")).sub("share/doc/shairport-2/nqptp/", "share/doc/#{NAME}/nqptp/")
    if File.directory?(File.join(@private_runtime, "share/doc/ruby"))
      notices += "\nPrivate CRuby #{RUBY_VERSION_PIN} runtime licenses: #{@prefix}/lib/#{NAME}/runtime/share/doc/ruby/\n"
    end
    File.write(File.join(docs, "copyright"), notices)
    %w[LICENSE COPYING PROVENANCE.md AUTHORS].each do |name|
      copy(File.join(SOURCE, "companion/nqptp", name), File.join(docs, "nqptp", name))
    end
    copy(File.join(SOURCE, "scripts/shairport-2.conf"), staged(File.join(@sysconfdir, "#{NAME}.conf.sample")))
    manual = File.read(File.join(SOURCE, "man/shairport-2.1"))
      .sub(".TH SHAIRPORT-2 1", ".TH SHAIRPORT-2-RUBY-CANDIDATE 1")
      .sub("shairport-2 \\- AirPlay", "#{NAME} \\- AirPlay")
      .gsub(/^\.B shairport-2(?= |$)/, ".B #{NAME}")
      .gsub("shairport-2.conf.sample", "#{NAME}.conf.sample")
      .gsub("shairport-2-nqptp (", "#{COMPANION} (")
      .gsub("shairport-2-nqptp companion", "#{COMPANION} companion")
      .sub(".SH SERVICE\n", ".SH SERVICE\nThe candidate and production units share receiver ports and NQPTP resources.\nStop existing receiver and companion processes before starting the candidate.\n")
    destination = staged(File.join(@prefix, "share/man/man1", "#{NAME}.1"))
    FileUtils.mkdir_p(File.dirname(destination))
    File.write(destination, manual)
  end

  def verify_commands
    command = staged(File.join(@prefix, "bin", NAME))
    companion = staged(File.join(@prefix, "bin", COMPANION))
    sample = staged(File.join(@sysconfdir, "#{NAME}.conf.sample"))
    # Remove the developer's Ruby paths and working-directory assumptions.
    env = { "PATH" => "/usr/bin:/bin", "RUBYOPT" => nil, "RUBYLIB" => nil, "GEM_HOME" => nil, "GEM_PATH" => nil }
    Dir.mktmpdir("candidate-check-") do |directory|
      receiver_version = capture(command, "--version", env: env, chdir: directory)
      expected = "#{VERSION}-AirPlay2-smi10-OpenSSL-Avahi-PulseAudio-sysconfdir:#{@sysconfdir}"
      raise "Unexpected candidate receiver identity: #{receiver_version}" unless receiver_version == expected

      timing_version = capture(companion, "--version", env: env, chdir: directory)
      raise "Unexpected candidate companion identity: #{timing_version}" unless timing_version.include?("#{VERSION}; NQPTP 1.2.8; Shared Memory Interface smi10")

      run(command, "--check-config", "--config", sample, env: env, chdir: directory)
      native_environment = runtime_env(@private_runtime).merge(
        "BUNDLE_GEMFILE" => File.join(@app, "Gemfile"), "BUNDLE_PATH" => File.join(@app, "vendor/bundle"),
        "BUNDLE_WITHOUT" => "test", "BUNDLE_FROZEN" => "true", "BUNDLE_DISABLE_SHARED_GEMS" => "true",
        "BUNDLE_APP_CONFIG" => File.join(@app, ".bundle"), "BUNDLE_USER_HOME" => File.join(@app, ".bundle-user"),
        "SHAIRPORT2_FFMPEG_ACCESSORS" => nil
      )
      run(File.join(@private_runtime, "bin/ruby"), "-I#{File.join(@app, 'lib')}", "-rbundler/setup",
          "-rshairport2/native/ffmpeg", "-rshairport2/native/posix_shared_memory", "-rshairport2/native/lib_plist",
          "-rshairport2/native/pulse_audio", "-rdbus", "-e", "puts 'Candidate native dependencies loaded'",
          env: native_environment, chdir: directory)
    end
  end

  def elf_dependencies
    binaries = []
    Find.find(@private) do |path|
      binaries << path if File.file?(path) && !File.symlink?(path) && File.binread(path, 4) == "\x7fELF".b
    end
    Dir.mktmpdir("candidate-shlibs-") do |directory|
      FileUtils.mkdir_p(File.join(directory, "debian"))
      File.write(File.join(directory, "debian/control"), <<~CONTROL)
        Source: #{NAME}
        Section: sound
        Priority: optional
        Maintainer: #{MAINTAINER}

        Package: #{NAME}
        Architecture: amd64
        Description: AirPlay 2 Ruby migration candidate
      CONTROL
      arguments = ["dpkg-shlibdeps", "-O", "-x#{NAME}", "-l#{File.join(@private_runtime, 'lib')}"] + binaries.map { |path| "-e#{path}" }
      dependencies = capture(*arguments, chdir: directory)[/^shlibs:Depends=(.*)$/, 1]
      raise "Could not determine dependencies for packaged Ruby/native ELF files" unless dependencies

      dependencies.split(", ")
    end
  end

  def build_deb
    control_dir = File.join(@stage, "DEBIAN")
    FileUtils.mkdir_p(control_dir)
    dependencies = elf_dependencies
    packages = dependencies.map { |dependency| dependency.split(/[ (]/, 2).first }
    dependencies += TARGET_DEPENDENCIES.reject { |dependency| packages.include?(dependency) }
    installed_size = capture("du", "-sk", @stage).split.first
    File.write(File.join(control_dir, "control"), <<~CONTROL)
      Package: #{NAME}
      Version: #{VERSION}
      Architecture: amd64
      Section: sound
      Priority: optional
      Maintainer: #{MAINTAINER}
      Installed-Size: #{installed_size}
      Depends: #{dependencies.join(', ')}
      Description: AirPlay 2 Ruby migration candidate
       Isolated development receiver and timing companion with a private, pinned Ruby runtime.
    CONTROL
    FileUtils.mkdir_p(@package_directory)
    package = File.join(@package_directory, "#{NAME}_#{VERSION}_amd64.deb")
    run("dpkg-deb", "--build", "--root-owner-group", @stage, package)
    File.write("#{package}.sha256", "#{Digest::SHA256.file(package).hexdigest}  #{File.basename(package)}\n")
    puts "Debian candidate: #{package}"
  end

  def copy(source, destination)
    FileUtils.mkdir_p(File.dirname(destination))
    FileUtils.cp(source, destination, preserve: true)
  end

  def copy_tree(source, destination)
    FileUtils.mkdir_p(File.dirname(destination))
    FileUtils.cp_r(source, destination, preserve: true)
  end
end

options = { runtime: RbConfig::CONFIG.fetch("prefix"), prefix: "/usr", offline: false }
parser = OptionParser.new do |opts|
  opts.banner = "Usage: #{File.basename($PROGRAM_NAME)} --stage DIRECTORY [options]"
  opts.on("--stage DIRECTORY") { |value| options[:stage] = value }
  opts.on("--runtime DIRECTORY") { |value| options[:runtime] = value }
  opts.on("--prefix PREFIX") { |value| options[:prefix] = value }
  opts.on("--sysconfdir DIRECTORY") { |value| options[:sysconfdir] = value }
  opts.on("--offline", "Install locked application gems from the runtime's local cache") { options[:offline] = true }
  opts.on("--deb DIRECTORY", "Build an isolated candidate Debian package on Ubuntu 26.04 AMD64") { |value| options[:package_directory] = value }
end
parser.parse!
abort parser.to_s unless options[:stage] && ARGV.empty?
options[:prefix] = File.expand_path(options[:prefix])
options[:sysconfdir] ||= options[:prefix] == "/usr" ? "/etc" : File.join(options[:prefix], "etc")
RubyCandidatePackage.new(**options).build
