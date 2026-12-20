# Run against a built C++ reference: bundle exec ruby -Ilib test/pairing/reference_pairing_check.rb build/cmake-4.2
require "open3"
require "tmpdir"
require "shairport2/pairing/pairing_session"
require "shairport2/pairing/setup_client"
require "shairport2/pairing/verify_client"
require "shairport2/pairing/fruit_client"

Pairing = Shairport2::Pairing
DEVICE_ID = "00:11:22:33:44:55"
PAYLOAD = Array.new(2050) { |index| index & 255 }.pack("C*")

def check_client(binary, mode)
  session = Pairing::PairingSession.new(device_id: DEVICE_ID, password: mode == "normal" ? "1234" : nil)
  verifier = Pairing::VerifyServer.new(device_id: DEVICE_ID)
  data_cipher = nil
  exchanges = 0
  Open3.popen3(binary, mode) do |input, output, errors, wait|
    output.each_line do |line|
      kind, *fields = line.split
      case kind
      when "S"
        reply = session.setup([fields.fetch(0)].pack("H*"))
        raise "Ruby setup rejected native #{mode} request: #{reply.inspect}" unless reply.status == 200 && reply.body

        input.puts(reply.body.unpack1("H*"))
        exchanges += 1
      when "V"
        response = verifier.exchange([fields.fetch(0)].pack("H*"))
        input.puts(response.unpack1("H*"))
        exchanges += 1
      when "K"
        secret = [fields.fetch(0)].pack("H*")
        if mode == "normal"
          raise "Verify secret mismatch" unless secret == verifier.shared_secret
          raise "Normal setup unexpectedly prepared channels" if session.control_cipher || session.event_cipher
        else
          raise "Expected 64-byte transient secret" unless secret.bytesize == 64
          data_cipher = session.prepare_data_cipher(18446744073709551615)
        end
      when "P"
        public_key = [fields.fetch(0)].pack("H*")
        expected = Pairing::Crypto::Ed25519Key.for_device_id(DEVICE_ID).public_key
        raise "Accessory identity mismatch" unless public_key == expected
      when "C"
        number = Integer(fields.fetch(0))
        cipher = [session.control_cipher, session.event_cipher, data_cipher].fetch(number)
        wire = [fields.fetch(1)].pack("H*")
        plaintext = cipher.decrypt_available(wire)
        raise "Reference channel #{number} plaintext mismatch" unless plaintext.plaintext == PAYLOAD && plaintext.consumed == wire.bytesize

        input.puts(cipher.encrypt(PAYLOAD).unpack1("H*"))
        exchanges += 1
      else
        raise "Unknown reference output #{line.inspect}"
      end
      input.flush
    end
    input.close
    raise "Reference #{mode} client failed: #{errors.read}" unless wait.value.success?
  end
  puts "Native #{mode} client and Ruby server: #{exchanges} pairing/cipher exchanges matched"
end

def check_server(binary, mode)
  transient = mode == "transient"
  client = Pairing::SetupClient.new(device_id: "ruby-controller", password: transient ? nil : "1234", transient: transient)
  verifier = nil
  ciphers = nil
  exchanges = 0
  Open3.popen3(binary, "server-#{mode}") do |input, output, errors, wait|
    input.puts(client.start.unpack1("H*"))
    output.each_line do |line|
      kind, *fields = line.split
      case kind
      when "S"
        request = client.advance([fields.fetch(0)].pack("H*"))
        input.puts(request.unpack1("H*")) if request
        exchanges += 1
      when "VSTART"
        verifier = Pairing::VerifyClient.new(credentials: client.result.credentials)
        input.puts(verifier.start.unpack1("H*"))
      when "V"
        request = verifier.advance([fields.fetch(0)].pack("H*"))
        input.puts(request.unpack1("H*")) if request
        exchanges += 1
      when "K"
        secret = [fields.fetch(0)].pack("H*")
        expected = transient ? client.result.shared_secret : verifier.shared_secret
        raise "Ruby client shared secret mismatch" unless expected == secret

        if transient
          ciphers = %i[control event data].map do |channel|
            Pairing::ChannelCipher.new(secret: expected, role: :client, channel: channel,
              salt_suffix: channel == :data ? "18446744073709551615" : "")
          end
        end
      when "C"
        number = Integer(fields.fetch(0))
        cipher = ciphers.fetch(number)
        wire = [fields.fetch(1)].pack("H*")
        decoded = cipher.decrypt_available(wire)
        raise "Ruby client channel #{number} plaintext mismatch" unless decoded.plaintext == PAYLOAD && decoded.consumed == wire.bytesize

        input.puts(cipher.encrypt(PAYLOAD).unpack1("H*"))
        exchanges += 1
      else
        raise "Unknown native server output #{line.inspect}"
      end
      input.flush
    end
    input.close
    raise "Reference #{mode} server failed: #{errors.read}" unless wait.value.success?
  end
  puts "Ruby #{mode} client and native server: #{exchanges} pairing/cipher exchanges matched"
end

def check_fruit(binary)
  fruit = Pairing::Fruit
  plist = Shairport2::Protocol::AP2::PropertyList
  peer = Pairing::Srp::Server.new(password: "1234", group: Pairing::Srp::FRUIT)
  reference_identity = verifier = expected_request = nil
  Open3.popen3(binary, "fruit") do |input, output, errors, wait|
    output.each_line do |line|
      kind, *fields = line.split
      case kind
      when "F"
        stage = Integer(fields.fetch(0))
        bytes = [fields.fetch(1)].pack("H*")
        body = plist.load(bytes)
        response = case stage
                   when 1
                     raise "Fruit first request differs" unless bytes == fruit::SetupClient.new(password: "1234").start

                     { "pk" => peer.public_key, "salt" => peer.salt }
                   when 2
                     proof = peer.verify(body.fetch("pk"), body.fetch("proof"))
                     raise "Native Fruit proof failed" unless proof && peer.shared_secret.bytesize == 40

                     { "proof" => proof }
                   when 3
                     key, iv = fruit.setup_key_and_iv(peer.shared_secret)
                     reference_identity = fruit.decrypt_gcm(key, iv, body.fetch("epk"), body.fetch("authTag"))
                     raise "Native Fruit GCM authentication failed" unless reference_identity&.bytesize == 32

                     { "epk" => "e".b * 32, "authTag" => "t".b * 16 }
                   end
        input.puts(plist.dump(response).unpack1("H*"))
      when "FKEY"
        credentials = Pairing::Credentials.import(fields.fetch(0), device_id: "1234567890ABCDEF")
        raise "Native Fruit identity export mismatch" unless credentials.identity.public_key == reference_identity

        # The old client uses an all-zero private ephemeral. Inject that same
        # scalar solely to compare request bytes; the Ruby default is random.
        ephemeral = Pairing::Crypto::X25519Key.from_private_key("\0" * 32)
        verifier = fruit::VerifyClient.new(credentials: credentials, ephemeral: ephemeral)
        expected_request = verifier.start
      when "FV"
        bytes = [fields.fetch(1)].pack("H*")
        raise "Native Fruit verify request #{fields[0]} differs" unless bytes == expected_request

        if fields.fetch(0) == "1"
          other = Pairing::Crypto::X25519Key.from_private_key("s" * 32)
          peer_response = other.public_key + "x" * 64
          expected_request = verifier.advance(peer_response)
          input.puts(peer_response.unpack1("H*"))
        else
          verifier.advance("")
          input.puts("")
        end
      when "FK"
        legacy = [fields.fetch(0)].pack("H*")
        unless legacy == "\0" * 32 && verifier.shared_secret.bytesize == 32 && verifier.shared_secret != legacy
          raise "Unexpected Fruit reference derived-secret comparison"
        end
      else
        raise "Unknown Fruit reference output #{line.inspect}"
      end
      input.flush
    end
    input.close
    raise "Native Fruit client failed: #{errors.read}" unless wait.value.success?
  end
  puts "Fruit binary plist, SRP proof, AES-GCM identity and AES-CTR verify bytes matched; Ruby returns the derived secret instead of the legacy zero value"
end

build = ARGV.fetch(0)
Dir.mktmpdir do |directory|
  binary = File.join(directory, "reference-pair-client")
  source = File.join(__dir__, "fixtures/reference_pair_client.cpp")
  command = [ENV.fetch("CXX", "c++"), "-std=c++20", "-I.", source, File.join(build, "libpair_ap.a"),
             "-lsodium", "-lgcrypt", "-lplist-2.0", "-o", binary]
  abort "Unable to build native pairing fixture" unless system(*command)

  check_client(binary, "transient")
  check_client(binary, "normal")
  check_server(binary, "transient")
  check_server(binary, "normal")
  check_fruit(binary)
end
