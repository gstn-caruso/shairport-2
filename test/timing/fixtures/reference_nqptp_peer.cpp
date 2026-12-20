// SPDX-License-Identifier: GPL-2.0-only
// Reference-only fixture using the existing NQPTP C++ implementation.
#include "nqptp-message-handlers.h"
#include "nqptp-ptp-definitions.h"
#include "runtime.hpp"
#include <cstring>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

namespace nqptp {
extern int reset_clock_smoothing;
extern int clock_is_active;
extern uint64_t clock_validity_expiration_time;
}

static int handlers() {
  shm_structure memory{};
  memory.version = NQPTP_SHM_STRUCTURES_VERSION;
  nqptp::shared_memory = &memory;
  std::string line;
  while (std::getline(std::cin, line)) {
    if (line == "reset") {
      memory = {};
      memory.version = NQPTP_SHM_STRUCTURES_VERSION;
      std::memset(nqptp::clocks_private, 0, sizeof(nqptp::clocks_private));
      nqptp::reset_clock_smoothing = 0;
      nqptp::clock_is_active = 0;
      nqptp::clock_validity_expiration_time = 0;
    } else {
      std::istringstream input(line);
      char kind;
      uint64_t time;
      input >> kind >> time;
      if (kind == 'C') {
        std::string command;
        std::getline(input, command);
        std::string bytes = "/nqptp" + command;
        bytes.push_back('\0');
        nqptp::handle_control_port_messages(bytes.data(), bytes.size(), nqptp::clocks_private, time);
      } else if (kind == 'P') {
        std::string peer, hex;
        input >> peer >> hex;
        std::vector<char> bytes;
        for (size_t i = 0; i + 1 < hex.size(); i += 2)
          bytes.push_back(static_cast<char>(std::stoul(hex.substr(i, 2), nullptr, 16)));
        int index = nqptp::find_clock_source_record(peer.data(), nqptp::clocks_private);
        if (index >= 0 && bytes.size() >= sizeof(nqptp::ptp_common_message_header)) {
          auto *clock = &nqptp::clocks_private[index];
          switch (bytes[0] & 0xf) {
          case nqptp::Announce: nqptp::handle_announce(bytes.data(), bytes.size(), clock, time); break;
          case nqptp::Sync: nqptp::handle_sync(bytes.data(), bytes.size(), clock, time); break;
          case nqptp::Follow_Up: nqptp::handle_follow_up(bytes.data(), bytes.size(), clock, time); break;
          }
        }
      }
    }
    auto &record = memory.main;
    std::cout << record.master_clock_id << ' ' << record.local_time << ' '
              << record.local_to_master_time_offset << ' ' << record.master_clock_start_time << std::endl;
  }
  return 0;
}

int main(int argc, char **argv) {
  if (argc == 2 && std::string(argv[1]) == "handlers") return handlers();
  if (argc != 2) return 1;
  nqptp::Endpoints endpoints;
  endpoints.ptp_address = endpoints.control_address = "127.0.0.2";
  endpoints.event_port = endpoints.general_port = endpoints.control_port = 0;
  endpoints.shared_memory_name = argv[1];
  nqptp::Runtime runtime(endpoints);
  const auto &bound = runtime.endpoints();
  std::cout << bound.event_port << ' ' << bound.general_port << ' ' << bound.control_port << std::endl;
  runtime.run();
}
