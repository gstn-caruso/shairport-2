// Reference-only fixture using the repository's pair_ap library.
#include "pair_ap/pair.h"
#include <gcrypt.h>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <memory>
#include <string>
#include <vector>

static void hex(const uint8_t *bytes, size_t length) {
  constexpr char digits[] = "0123456789abcdef";
  for (size_t i = 0; i < length; ++i)
    std::cout << digits[bytes[i] >> 4] << digits[bytes[i] & 15];
  std::cout << std::endl;
}

static std::vector<uint8_t> receive() {
  std::string line;
  std::getline(std::cin, line);
  std::vector<uint8_t> bytes;
  for (size_t i = 0; i + 1 < line.size(); i += 2)
    bytes.push_back(static_cast<uint8_t>(std::stoul(line.substr(i, 2), nullptr, 16)));
  return bytes;
}

static int channels(const pair_result *result, int first_channel = 0) {
  std::vector<uint8_t> payload(2050);
  for (size_t i = 0; i < payload.size(); ++i) payload[i] = static_cast<uint8_t>(i);
  for (int number = 0; number < 3; ++number) {
    auto salt = number == 2 ? "18446744073709551615" : "";
    std::unique_ptr<pair_cipher_context, decltype(&pair_cipher_free)> cipher(
        pair_cipher_new(first_channel ? PAIR_SERVER_HOMEKIT : PAIR_CLIENT_HOMEKIT_NORMAL, first_channel + number,
                        result->shared_secret, result->shared_secret_len, salt), pair_cipher_free);
    if (!cipher) return 11;
    for (int exchange = 0; exchange < 2; ++exchange) {
      uint8_t *out = nullptr;
      size_t length = 0;
      if (pair_encrypt(&out, &length, payload.data(), payload.size(), cipher.get()) != static_cast<ssize_t>(payload.size())) return 12;
      std::unique_ptr<uint8_t, decltype(&std::free)> wire(out, std::free);
      std::cout << "C " << number << " ";
      hex(wire.get(), length);
      auto incoming = receive();
      uint8_t *plain = nullptr;
      length = 0;
      if (pair_decrypt(&plain, &length, incoming.data(), incoming.size(), cipher.get()) != static_cast<ssize_t>(incoming.size())) return 13;
      std::unique_ptr<uint8_t, decltype(&std::free)> decrypted(plain, std::free);
      if (length != payload.size() || std::memcmp(plain, payload.data(), length) != 0) return 14;
    }
  }
  return 0;
}

struct SavedPairing {
  uint8_t public_key[32]{};
  std::string identifier;
};

static int add_pairing(uint8_t *key, const char *identifier, void *arg) {
  auto &saved = *static_cast<SavedPairing *>(arg);
  std::memcpy(saved.public_key, key, sizeof(saved.public_key));
  saved.identifier = identifier;
  return 0;
}

static int get_pairing(uint8_t *key, const char *identifier, void *arg) {
  auto &saved = *static_cast<SavedPairing *>(arg);
  if (saved.identifier != identifier) return -1;
  std::memcpy(key, saved.public_key, sizeof(saved.public_key));
  return 0;
}

static int server(bool transient) {
  SavedPairing saved;
  const char *device_id = "00:11:22:33:44:55";
  std::unique_ptr<pair_setup_context, decltype(&pair_setup_free)> setup(
      pair_setup_new(PAIR_SERVER_HOMEKIT, transient ? nullptr : "1234", add_pairing, &saved, device_id), pair_setup_free);
  if (!setup) return 20;
  for (int stage = 1; stage <= (transient ? 2 : 3); ++stage) {
    auto request = receive();
    uint8_t *out = nullptr;
    size_t length = 0;
    if (pair_setup(&out, &length, setup.get(), request.data(), request.size()) != 0) {
      std::cerr << pair_setup_errmsg(setup.get()) << std::endl;
      return 21;
    }
    std::unique_ptr<uint8_t, decltype(&std::free)> response(out, std::free);
    std::cout << "S ";
    hex(response.get(), length);
  }
  pair_result *result = nullptr;
  if (pair_setup_result(nullptr, &result, setup.get()) != 0) return 22;
  if (transient) {
    std::cout << "K ";
    hex(result->shared_secret, result->shared_secret_len);
    return channels(result, 3);
  }
  std::unique_ptr<pair_verify_context, decltype(&pair_verify_free)> verify(
      pair_verify_new(PAIR_SERVER_HOMEKIT, nullptr, get_pairing, &saved, device_id), pair_verify_free);
  if (!verify) return 23;
  std::cout << "VSTART" << std::endl;
  for (int stage = 1; stage <= 2; ++stage) {
    auto request = receive();
    uint8_t *out = nullptr;
    size_t length = 0;
    if (pair_verify(&out, &length, verify.get(), request.data(), request.size()) != 0) {
      std::cerr << pair_verify_errmsg(verify.get()) << std::endl;
      return 24;
    }
    std::unique_ptr<uint8_t, decltype(&std::free)> response(out, std::free);
    std::cout << "V ";
    hex(response.get(), length);
  }
  if (pair_verify_result(&result, verify.get()) != 0) return 25;
  std::cout << "K ";
  hex(result->shared_secret, result->shared_secret_len);
  return 0;
}

static int fruit_client() {
  std::unique_ptr<pair_setup_context, decltype(&pair_setup_free)> setup(
      pair_setup_new(PAIR_CLIENT_FRUIT, "1234", nullptr, nullptr, "fruit-client"), pair_setup_free);
  if (!setup) return 30;
  for (int stage = 1; stage <= 3; ++stage) {
    size_t length = 0;
    uint8_t *out = stage == 1 ? pair_setup_request1(&length, setup.get()) :
                   stage == 2 ? pair_setup_request2(&length, setup.get()) : pair_setup_request3(&length, setup.get());
    std::unique_ptr<uint8_t, decltype(&std::free)> request(out, std::free);
    if (!request) return 31;
    std::cout << "F " << stage << ' ';
    hex(request.get(), length);
    auto incoming = receive();
    int status = stage == 1 ? pair_setup_response1(setup.get(), incoming.data(), incoming.size()) :
                 stage == 2 ? pair_setup_response2(setup.get(), incoming.data(), incoming.size()) :
                 pair_setup_response3(setup.get(), incoming.data(), incoming.size());
    if (status != 0) return 32;
  }
  pair_result *result = nullptr;
  const char *keys = nullptr;
  if (pair_setup_result(&keys, &result, setup.get()) != 0) return 33;
  std::cout << "FKEY " << keys << std::endl;
  std::unique_ptr<pair_verify_context, decltype(&pair_verify_free)> verify(
      pair_verify_new(PAIR_CLIENT_FRUIT, keys, nullptr, nullptr, "1234567890ABCDEF"), pair_verify_free);
  if (!verify) return 34;
  for (int stage = 1; stage <= 2; ++stage) {
    size_t length = 0;
    uint8_t *out = stage == 1 ? pair_verify_request1(&length, verify.get()) : pair_verify_request2(&length, verify.get());
    std::unique_ptr<uint8_t, decltype(&std::free)> request(out, std::free);
    if (!request) return 35;
    std::cout << "FV " << stage << ' ';
    hex(request.get(), length);
    auto incoming = receive();
    int status = stage == 1 ? pair_verify_response1(verify.get(), incoming.data(), incoming.size()) :
                              pair_verify_response2(verify.get(), incoming.data(), incoming.size());
    if (status != 0) return 36;
  }
  if (pair_verify_result(&result, verify.get()) != 0) return 37;
  std::cout << "FK ";
  hex(result->shared_secret, result->shared_secret_len);
  return 0;
}

int main(int argc, char **argv) {
  if (argc != 2 || !gcry_check_version(nullptr)) return 1;
  gcry_control(GCRYCTL_INITIALIZATION_FINISHED, 0);
  if (std::string(argv[1]) == "server-transient") return server(true);
  if (std::string(argv[1]) == "server-normal") return server(false);
  if (std::string(argv[1]) == "fruit") return fruit_client();
  bool transient = std::string(argv[1]) == "transient";
  auto type = transient ? PAIR_CLIENT_HOMEKIT_TRANSIENT : PAIR_CLIENT_HOMEKIT_NORMAL;
  std::unique_ptr<pair_setup_context, decltype(&pair_setup_free)> setup(
      pair_setup_new(type, transient ? "3939" : "1234", nullptr, nullptr, "ordinary-client"), pair_setup_free);
  if (!setup) return 2;
  for (int stage = 1; stage <= (transient ? 2 : 3); ++stage) {
    size_t length = 0;
    uint8_t *out = stage == 1 ? pair_setup_request1(&length, setup.get()) :
                   stage == 2 ? pair_setup_request2(&length, setup.get()) : pair_setup_request3(&length, setup.get());
    std::unique_ptr<uint8_t, decltype(&std::free)> request(out, std::free);
    if (!request) return 3;
    std::cout << "S ";
    hex(request.get(), length);
    auto incoming = receive();
    int status = stage == 1 ? pair_setup_response1(setup.get(), incoming.data(), incoming.size()) :
                 stage == 2 ? pair_setup_response2(setup.get(), incoming.data(), incoming.size()) :
                 pair_setup_response3(setup.get(), incoming.data(), incoming.size());
    if (status != 0) {
      std::cerr << pair_setup_errmsg(setup.get()) << std::endl;
      return 4;
    }
  }
  pair_result *result = nullptr;
  const char *keys = nullptr;
  if (pair_setup_result(&keys, &result, setup.get()) != 0) return 5;
  if (transient) {
    std::cout << "K ";
    hex(result->shared_secret, result->shared_secret_len);
    return channels(result);
  }
  std::cout << "P ";
  hex(result->server_public_key, sizeof(result->server_public_key));
  std::unique_ptr<pair_verify_context, decltype(&pair_verify_free)> verify(
      pair_verify_new(PAIR_CLIENT_HOMEKIT_NORMAL, keys, nullptr, nullptr, "ordinary-client"), pair_verify_free);
  if (!verify) return 6;
  for (int stage = 1; stage <= 2; ++stage) {
    size_t length = 0;
    uint8_t *out = stage == 1 ? pair_verify_request1(&length, verify.get()) : pair_verify_request2(&length, verify.get());
    std::unique_ptr<uint8_t, decltype(&std::free)> request(out, std::free);
    if (!request) return 7;
    std::cout << "V ";
    hex(request.get(), length);
    auto incoming = receive();
    int status = stage == 1 ? pair_verify_response1(verify.get(), incoming.data(), incoming.size()) :
                              pair_verify_response2(verify.get(), incoming.data(), incoming.size());
    if (status != 0) {
      std::cerr << pair_verify_errmsg(verify.get()) << std::endl;
      return 8;
    }
  }
  if (pair_verify_result(&result, verify.get()) != 0) return 9;
  std::cout << "K ";
  hex(result->shared_secret, result->shared_secret_len);
}
