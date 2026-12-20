require "open3"

module Shairport2
  ProgramVersion = Data.define(:package_version, :source_version, :sysconfdir) do
    def initialize(package_version:, sysconfdir:, source_version: nil)
      super(package_version: package_version.dup.freeze, source_version: source_version&.dup&.freeze,
            sysconfdir: sysconfdir.dup.freeze)
    end

    def self.for_source_tree(root, sysconfdir:)
      package_version = File.read(File.join(root, "VERSION")).strip
      source_version = git_description(root) if File.exist?(File.join(root, ".git"))
      new(package_version: package_version, sysconfdir: sysconfdir, source_version: source_version)
    end

    def self.git_description(root)
      description, status = Open3.capture2e("git", "describe", "--tags", "--dirty", "--broken", "--always", chdir: root)
      status.success? ? description.strip : "NA"
    rescue Errno::ENOENT
      nil
    end
    private_class_method :git_description

    def firmware_version
      source_version.to_s.empty? ? package_version : source_version
    end

    def detailed_version
      "#{firmware_version}-AirPlay2-smi10-OpenSSL-Avahi-PulseAudio-sysconfdir:#{sysconfdir}"
    end

    def default_configuration_path
      File.join(sysconfdir, "shairport-2.conf")
    end
  end
end
