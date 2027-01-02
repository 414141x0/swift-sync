#include "csync.h"
#include <errno.h>
#include <fcntl.h>
#include <os/os_sync_wait_on_address.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

_Alignas(128) uint64_t csync_readers[csync_table_count];

static int32_t csync_wait(void *__single address, uint64_t expected, size_t size, uint64_t nanoseconds) {
    int waiters = nanoseconds == UINT64_MAX
        ? os_sync_wait_on_address(address, expected, size, OS_SYNC_WAIT_ON_ADDRESS_NONE)
        : os_sync_wait_on_address_with_timeout(address, expected, size, OS_SYNC_WAIT_ON_ADDRESS_NONE, OS_CLOCK_MACH_ABSOLUTE_TIME, nanoseconds);
    return waiters < 0 ? errno : 0;
}

static void csync_wake(void *__single address, size_t size, bool all) {
    if (all) (void)os_sync_wake_by_address_all(address, size, OS_SYNC_WAKE_BY_ADDRESS_NONE);
    else (void)os_sync_wake_by_address_any(address, size, OS_SYNC_WAKE_BY_ADDRESS_NONE);
}

int32_t csync_wait32(uint32_t *__single address, uint32_t expected, uint64_t nanoseconds) { return csync_wait(address, expected, 4, nanoseconds); }
int32_t csync_wait64(uint64_t *__single address, uint64_t expected, uint64_t nanoseconds) { return csync_wait(address, expected, 8, nanoseconds); }
void csync_wake32(uint32_t *__single address, bool all) { csync_wake(address, 4, all); }
void csync_wake64(uint64_t *__single address, bool all) { csync_wake(address, 8, all); }

// The system says where its pages are, but not in the type how many there are. This is the one place that does.
static void *__sized_by_or_null(size) csync_mapped(size_t size, int flags, int file) {
    void *__unsafe_indexable start = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | flags, file, 0);
    return start == MAP_FAILED ? NULL : __unsafe_forge_bidi_indexable(void *, start, size);
}
void *__sized_by_or_null(size) csync_pages(size_t size) { return csync_mapped(size, MAP_ANON, -1); }
void *csync_map(const char *__null_terminated path, size_t *__single size) {
    int file = open(path, O_RDONLY | O_CLOEXEC);
    if (file < 0) return NULL;
    struct stat about;
    void *__single start = NULL;
    if (fstat(file, &about) == 0 && S_ISREG(about.st_mode) && about.st_size > 0) {
        *size = (size_t)about.st_size;
        start = csync_mapped(*size, 0, file);
    }
    close(file);
    return start;
}
void csync_give_back(void *__sized_by(size) start, size_t size) { if (size > 0) munmap(start, size); }

uint64_t csync_now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
