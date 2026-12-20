/* SPDX-License-Identifier: GPL-2.0-only */
#include "timing/nqptp-shm-structures.h"
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static void publish(struct shm_structure *memory, uint64_t n) {
    memory->main.master_clock_id = n;
    memory->main.local_time = n * 2;
    memory->main.local_to_master_time_offset = n * 3;
    memory->main.master_clock_start_time = n * 4;
    __sync_synchronize();
    memory->secondary = memory->main;
    __sync_synchronize();
}

static int read_samples(const struct shm_structure *memory, uint64_t count) {
    struct timespec start, now;
    clock_gettime(CLOCK_MONOTONIC, &start);
    uint64_t previous = 0;
    unsigned distinct = 0;
    do {
        struct shm_structure first, second;
        __sync_synchronize();
        memcpy(&first, memory, sizeof(first));
        __sync_synchronize();
        memcpy(&second, memory, sizeof(second));
        if (memcmp(&first.main, &second.secondary, sizeof(first.main)) == 0) {
            uint64_t n = first.main.master_clock_id;
            if (first.version != NQPTP_SHM_STRUCTURES_VERSION || first.main.local_time != n * 2 ||
                first.main.local_to_master_time_offset != n * 3 ||
                first.main.master_clock_start_time != n * 4)
                return 3;
            if (n != previous) {
                previous = n;
                distinct++;
            }
            if (n == count) {
                printf("%u\n", distinct);
                return 0;
            }
        }
        clock_gettime(CLOCK_MONOTONIC, &now);
    } while (now.tv_sec - start.tv_sec < 5);
    return 4;
}

int main(int argc, char **argv) {
    if (argc != 4) return 1;
    int writing = strcmp(argv[1], "write") == 0;
    uint64_t count = strtoull(argv[3], NULL, 10);
    int fd = shm_open(argv[2], writing ? O_RDWR : O_RDONLY, 0);
    if (fd < 0) return 2;
    struct shm_structure *memory = mmap(NULL, sizeof(*memory),
        writing ? PROT_READ | PROT_WRITE : PROT_READ, MAP_SHARED, fd, 0);
    close(fd);
    if (memory == MAP_FAILED) return 2;
    puts("ready");
    fflush(stdout);
    int result = 0;
    if (writing) {
        for (uint64_t n = 1; n <= count; n++) {
            publish(memory, n);
            if ((n % 25) == 0) usleep(100);
        }
    } else {
        result = read_samples(memory, count);
    }
    munmap(memory, sizeof(*memory));
    return result;
}
