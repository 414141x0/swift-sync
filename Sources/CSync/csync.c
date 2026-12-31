#include "csync.h"
#include <errno.h>
#include <os/os_sync_wait_on_address.h>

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
