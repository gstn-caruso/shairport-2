// Reference-only fixture using the receiver's actual ptp-utilities object.
#include "runtime/common.h"
#include "timing/ptp-utilities.h"
#include <cstdlib>
#include <iostream>
#include <string>

extern "C" {
shairport_cfg config{};
void _debug(const char *, int, int, const char *, ...) {}
void _die(const char *, int, const char *, ...) { std::abort(); }
int _safe_socket_close(const char *, int, int *fd) { return close(*fd); }
}

int main(int argc, char **argv) {
  if (argc != 2) return 1;
  config.nqptp_shared_memory_interface_name = argv[1];
  if (ptp_shm_interface_open() != 0) return 2;
  std::cout << ptp_get_clock_version() << std::endl;
  std::string line;
  while (std::getline(std::cin, line)) {
    uint64_t id, time, offset, start;
    int status = ptp_get_clock_info(&id, &time, &offset, &start);
    std::cout << status << ' ' << id << ' ' << time << ' ' << offset << ' ' << start << std::endl;
  }
  return ptp_shm_interface_close() == 0 ? 0 : 3;
}
