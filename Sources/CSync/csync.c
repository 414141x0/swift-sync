// CSync/csync.c
// Hardened Darwin OS synchronization primitives for `swift-sync`.
// Zero heap allocation, strict `-fbounds-safety`, `-Wlifetime-safety`, `-Wfunction-effects`.

#include "csync.h"
#include <errno.h>
#include <os/lock.h>
#include <os/os_sync_wait_on_address.h>
#include <stdatomic.h>

_Static_assert(sizeof(os_unfair_lock) == sizeof(uint32_t), "os_unfair_lock must be 32-bit");
_Static_assert(_Alignof(os_unfair_lock) == _Alignof(uint32_t), "os_unfair_lock alignment must be 4");

bool csync_unfair_trylock(uint32_t *__single lock) {
    return os_unfair_lock_trylock((os_unfair_lock *__single)lock);
}

void csync_unfair_lock_slow(uint32_t *__single lock, uint32_t *__single waiters) {
    _Atomic uint32_t *__single w = (_Atomic uint32_t *__single)waiters;
    uint32_t prior = atomic_fetch_add_explicit(w, 1, memory_order_relaxed);
    os_unfair_lock_flags_t flags = (prior == 0)
        ? OS_UNFAIR_LOCK_FLAG_ADAPTIVE_SPIN
        : OS_UNFAIR_LOCK_FLAG_NONE;
    os_unfair_lock_lock_with_flags((os_unfair_lock *__single)lock, flags);
    atomic_fetch_sub_explicit(w, 1, memory_order_relaxed);
}

void csync_unfair_unlock(uint32_t *__single lock) {
    os_unfair_lock_unlock((os_unfair_lock *__single)lock);
}

void csync_unfair_assert_owner(const uint32_t *__single lock) {
    os_unfair_lock_assert_owner((const os_unfair_lock *__single)lock);
}

int32_t csync_wait32(uint32_t *__single addr, uint32_t expected, uint64_t timeout_ns) {
    int rc;
    if (timeout_ns == UINT64_MAX) {
        rc = os_sync_wait_on_address(addr, expected, sizeof(uint32_t), OS_SYNC_WAIT_ON_ADDRESS_NONE);
    } else {
        rc = os_sync_wait_on_address_with_timeout(
            addr, expected, sizeof(uint32_t),
            OS_SYNC_WAIT_ON_ADDRESS_NONE, OS_CLOCK_MACH_ABSOLUTE_TIME, timeout_ns
        );
    }
    return rc == 0 ? 0 : (int32_t)errno;
}

void csync_wake32_one(uint32_t *__single addr) {
    (void)os_sync_wake_by_address_any(addr, sizeof(uint32_t), OS_SYNC_WAKE_BY_ADDRESS_NONE);
}

void csync_wake32_all(uint32_t *__single addr) {
    (void)os_sync_wake_by_address_all(addr, sizeof(uint32_t), OS_SYNC_WAKE_BY_ADDRESS_NONE);
}

int32_t csync_wait64(uint64_t *__single addr, uint64_t expected, uint64_t timeout_ns) {
    int rc;
    if (timeout_ns == UINT64_MAX) {
        rc = os_sync_wait_on_address(addr, expected, sizeof(uint64_t), OS_SYNC_WAIT_ON_ADDRESS_NONE);
    } else {
        rc = os_sync_wait_on_address_with_timeout(
            addr, expected, sizeof(uint64_t),
            OS_SYNC_WAIT_ON_ADDRESS_NONE, OS_CLOCK_MACH_ABSOLUTE_TIME, timeout_ns
        );
    }
    return rc == 0 ? 0 : (int32_t)errno;
}

void csync_wake64_one(uint64_t *__single addr) {
    (void)os_sync_wake_by_address_any(addr, sizeof(uint64_t), OS_SYNC_WAKE_BY_ADDRESS_NONE);
}

void csync_wake64_all(uint64_t *__single addr) {
    (void)os_sync_wake_by_address_all(addr, sizeof(uint64_t), OS_SYNC_WAKE_BY_ADDRESS_NONE);
}
