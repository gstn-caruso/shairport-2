require "minitest/autorun"
require "shairport2/pairing/management"

class PairingManagementTest < Minitest::Test
  Pairing = Shairport2::Pairing

  def setup
    @directory = Pairing::Directory.new
    @management = Pairing::Management.new(@directory)
  end

  def request(id, key = nil)
    message = Pairing::Tlv.new.add_byte(:state, 1).add(:identifier, id)
    message.add(:public_key, key) if key
    message.encode
  end

  def test_empty_list_and_add_remove_have_reference_tlv_order_and_permissions
    assert_equal [6, 1, 2].pack("C*"), @management.list("")
    assert_equal [6, 1, 2].pack("C*"), @management.add(request("alpha", "a" * 32))
    @management.add(request("beta", "b" * 32))
    @management.add(request("alpha", "c" * 32))
    expected = Pairing::Tlv.new.add_byte(:state, 2).add(:identifier, "beta").add(:public_key, "b" * 32)
      .add_byte(:permissions, 1).add(:separator, "").add(:identifier, "alpha").add(:public_key, "c" * 32)
      .add_byte(:permissions, 1).encode
    assert_equal expected, @management.list("ignored")
    assert_equal [6, 1, 2].pack("C*"), @management.remove(request("absent"))
    @management.remove(request("alpha"))
    assert_nil @directory.lookup("alpha")
    assert_equal "b" * 32, @directory.lookup("beta")
  end

  def test_missing_or_invalid_public_key_does_not_mutate_directory
    assert_raises(Pairing::Management::InvalidRequest) { @management.add(request("alpha")) }
    assert_raises(Pairing::Management::InvalidRequest) { @management.add(request("alpha", "short")) }
    assert_raises(Pairing::Management::InvalidRequest) { @management.add(request("a" * 64, "k" * 32)) }
    assert_empty @directory.snapshot
    assert_equal [6, 1, 2].pack("C*"), @management.remove(request("absent"))
  end

  def test_snapshot_owns_records_across_replacement_removal_and_concurrent_updates
    original = "a" * 32
    @directory.upsert("alpha", original)
    original.replace("other")
    @directory.upsert("beta", "b" * 32)
    snapshot = @directory.snapshot
    @directory.upsert("alpha", "c" * 32)
    @directory.remove("beta")
    assert_equal ["beta", "alpha"], snapshot.map(&:identifier)
    assert_equal ["b" * 32, "a" * 32], snapshot.map(&:public_key)
    assert_equal ["c" * 32], @directory.snapshot.map(&:public_key)
    threads = (1..4).map do |worker|
      Thread.new do
        300.times.all? do |index|
          @directory.upsert("shared", [worker].pack("C") * 32)
          complete = @directory.snapshot.all? { |record| record.public_key.bytes.uniq.size == 1 }
          @directory.remove("shared") if index % 3 == 0
          complete
        end
      end
    end
    assert threads.all?(&:value)
  end
end
