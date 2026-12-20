module Shairport2
  module Discovery
    class TxtRecords
      def initialize(network:, identity:, public_key:)
        @network = network
        @identity = identity
        @key = public_key.unpack1("H*")
        @features = format("0x%X,0x%X", identity.features & 0xffffffff, identity.features >> 32)
      end

      def raop(status_flags:)
        entries = ["cn=0,1", "da=true", "et=0,1"]
        entries << "pw=true" if @network.password
        bounded(entries + ["ft=#{@features}", "fv=#{@network.firmware_version}", format("sf=0x%X", status_flags),
                            "am=#{@network.model}", "pk=#{@key}", "tp=UDP", "vn=65537", "vs=#{@network.srcvers}", "ov=#{@network.osvers}"], 127)
      end

      def airplay(status_flags:, group_id: nil, group_contains_leader: false)
        flags = format("flags=0x%X", status_flags)
        bounded(["acl=0", *identity_records, flags, *group_records(group_id, group_contains_leader), *version_records,
                 "fv=#{@network.firmware_version}"], 127)
      end

      def info(status_flags:, group_id: nil, group_contains_leader: false)
        flags = format("flags=0x%x", status_flags)
        entries = ["acl=0", "btaddr=00:00:00:00:00:00", *identity_records, flags,
                   *group_records(group_id, group_contains_leader), "pgid=#{@identity.pgid}", *version_records]
        bounded(entries, 255).map { |entry| [entry.bytesize].pack("C") + entry }.join.b
      end

      private

      # Reference TXT records use fixed C buffers, including a terminator.
      def bounded(entries, limit)
        entries.map do |entry|
          bytes = entry.b
          bytes.byteslice(0, [limit, bytes.index("\0") || bytes.bytesize].min)
        end
      end

      def identity_records
        ["deviceid=#{@identity.device_id}", "fex=#{@identity.fex}", "features=#{@features}"]
      end

      def group_records(group_id, group_contains_leader)
        ["gid=#{group_id || @identity.pi}", "igl=0", "gcgl=#{group_contains_leader ? 1 : 0}"]
      end

      def version_records
        ["model=#{@network.model}", "protovers=1.1", "pi=#{@identity.pi}", "psi=#{@identity.psi}", "pk=#{@key}",
         "srcvers=#{@network.srcvers}", "osvers=#{@network.osvers}", "vv=2"]
      end
    end
  end
end
