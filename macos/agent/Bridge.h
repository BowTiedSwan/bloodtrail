#include <stdint.h>
#include <stddef.h>

// Read-only subset of mac.m.
int32_t bt_memory(uint64_t *, uint64_t *);
int32_t bt_disk(uint64_t *, uint64_t *);
int64_t bt_procs(uint64_t *, size_t);
uint64_t bt_path(uint32_t, uint8_t *, size_t);
int64_t bt_tcp(uint32_t, uint8_t *, size_t);

int pressure_level(void);
int cpu_ticks(uint64_t *, uint64_t *);
int64_t swap_used(void);
int local_listen(const char *dir);
int local_connect(const char *dir);
int local_accept(int server);
