#include "Bridge.h"
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <stdio.h>
#include <string.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/un.h>
#include <unistd.h>

// Short samples can see identical cached HOST_CPU_LOAD_INFO totals. Read each
// processor's counters instead, and add in 64 bits before computing deltas.
int cpu_ticks(uint64_t *total, uint64_t *idle) {
    natural_t cores = 0;
    processor_info_array_t info = NULL;
    mach_msg_type_number_t n = 0;
    mach_port_t host = mach_host_self();
    kern_return_t rc = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &n);
    mach_port_deallocate(mach_task_self(), host);
    if (rc != KERN_SUCCESS) return 0;
    *idle = *total = 0;
    for (unsigned i = 0; i < n; i++) {
        *total += (uint32_t)info[i];
        if (i % CPU_STATE_MAX == CPU_STATE_IDLE) *idle += (uint32_t)info[i];
    }
    vm_deallocate(mach_task_self(), (vm_address_t)info, n * sizeof(*info));
    return cores > 0 && n == cores * CPU_STATE_MAX;
}

int pressure_level(void) {
    int level = 0;
    size_t n = sizeof level;
    return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &n, NULL, 0) ? 0 : level;
}

int64_t swap_used(void) {
    struct xsw_usage usage;
    size_t n = sizeof usage;
    return sysctlbyname("vm.swapusage", &usage, &n, NULL, 0) ? -1 : (int64_t)usage.xsu_used;
}

static int address(const char *dir, struct sockaddr_un *a) {
    struct stat s;
    if (lstat(dir, &s) || !S_ISDIR(s.st_mode) || s.st_uid != getuid() || (s.st_mode & 077))
        return -1;
    memset(a, 0, sizeof *a);
    a->sun_family = AF_UNIX;
    a->sun_len = sizeof *a;
    int n = snprintf(a->sun_path, sizeof a->sun_path, "%s/v1.sock", dir);
    return n > 0 && (size_t)n < sizeof a->sun_path ? 0 : -1;
}

int local_listen(const char *dir) {
    struct sockaddr_un a;
    if (mkdir(dir, 0700) && errno != EEXIST) return -1;
    if (address(dir, &a)) return -1;
    // Hold this lock for the process lifetime. Only its owner may replace a stale socket.
    int lock = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (lock < 0) return -1;
    if (flock(lock, LOCK_EX | LOCK_NB)) { close(lock); return -1; }
    struct stat old;
    if (!lstat(a.sun_path, &old) && S_ISSOCK(old.st_mode)) unlink(a.sun_path);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd >= 0 && !bind(fd, (struct sockaddr *)&a, sizeof a) && !listen(fd, 16)) return fd;
    if (fd >= 0) close(fd);
    close(lock);
    return -1;
}

static int check_peer(int fd) {
    if (fd < 0) return -1;
    uid_t uid;
    gid_t gid;
    struct timeval limit = { .tv_usec = 500000 };
    if (getpeereid(fd, &uid, &gid) || uid != getuid() ||
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit) ||
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof limit)) {
        close(fd);
        return -1;
    }
    return fd;
}

int local_connect(const char *dir) {
    struct sockaddr_un a;
    if (address(dir, &a)) return -1;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    if (!connect(fd, (struct sockaddr *)&a, sizeof a)) return check_peer(fd);
    close(fd);
    return -1;
}

int local_accept(int server) {
    return check_peer(accept(server, NULL, NULL));
}
