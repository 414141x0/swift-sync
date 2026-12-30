// CSync/include/csync.h
// Minimal, bounds-safe, lifetime-checked, zero-allocation OS wait & ARM64 hint bridge for `Sync`.
// Compiled with: -fbounds-safety -Wlifetime-safety -Wfunction-effects -ftrivial-auto-var-init=zero -Wall -Wextra -Werror.

#ifndef CSYNC_H
#define CSYNC_H

#include <ptrcheck.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__has_attribute) && __has_attribute(nonallocating)
#define CSYNC_NONALLOCATING __attribute__((nonallocating))
#else
#define CSYNC_NONALLOCATING
#endif

#if defined(__has_attribute) && __has_attribute(nonblocking)
#define CSYNC_NONBLOCKING __attribute__((nonblocking))
#else
#define CSYNC_NONBLOCKING
#endif

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - Darwin `os_unfair_lock` & Depth-Gated Adaptive Slow Path (Full XNU Priority Inheritance)

/// Non-blocking single-attempt acquire on a 4-byte `os_unfair_lock` storage word.
/// Returns `true` if acquired (no spurious failures).
bool csync_unfair_trylock(uint32_t *__single lock);

/// Contended acquire on a 4-byte `os_unfair_lock` with depth-gated adaptive spinning:
/// - When `*waiters == 0` (first contending thread), uses `OS_UNFAIR_LOCK_FLAG_ADAPTIVE_SPIN`
///   so XNU spins briefly only while the lock holder is actively running on-core.
/// - When `*waiters > 0` (deep queue), uses `OS_UNFAIR_LOCK_FLAG_NONE` to park immediately
///   in XNU with full kernel Priority Inheritance and zero cache-line thundering herd.
void csync_unfair_lock_slow(uint32_t *__single lock, uint32_t *__single waiters);

/// Releases an owned 4-byte `os_unfair_lock`.
void csync_unfair_unlock(uint32_t *__single lock);

/// Traps if the calling thread does not currently own `lock`.
void csync_unfair_assert_owner(const uint32_t *__single lock);

// MARK: - Kernel Address Wait/Wake (`os_sync_wait_on_address`)

/// Blocks while `*addr == expected`, or until `timeout_ns` nanoseconds elapse (`UINT64_MAX` = infinite).
/// Returns `0` on wake, or a positive `errno` (`ETIMEDOUT`, `EAGAIN`, `EINTR`, ...).
int32_t csync_wait32(uint32_t *__single addr, uint32_t expected, uint64_t timeout_ns);

/// Wakes at least one thread blocked in `csync_wait32` on `addr`.
void csync_wake32_one(uint32_t *__single addr);

/// Wakes all threads blocked in `csync_wait32` on `addr`.
void csync_wake32_all(uint32_t *__single addr);

/// 64-bit variant of `csync_wait32`.
int32_t csync_wait64(uint64_t *__single addr, uint64_t expected, uint64_t timeout_ns);

/// Wakes at least one thread blocked in `csync_wait64` on `addr`.
void csync_wake64_one(uint64_t *__single addr);

/// Wakes all threads blocked in `csync_wait64` on `addr`.
void csync_wake64_all(uint64_t *__single addr);

// MARK: - Pure Hardware Hints & Cycle Counter (Compile-Time Verified Non-Allocating & Non-Blocking)

/// Yields execution pipeline briefly during bounded spin-wait loops (`isb sy` on Apple Silicon).
CSYNC_NONALLOCATING CSYNC_NONBLOCKING
static inline void csync_pause(void) {
#if defined(__arm64__) || defined(__aarch64__)
    __asm__ volatile("isb sy" ::: "memory");
#elif defined(__x86_64__)
    __asm__ volatile("pause" ::: "memory");
#endif
}

/// ARMv8.5 Speculation Barrier (`sb`, falling back to `dsb sy; isb sy` on older cores).
CSYNC_NONALLOCATING CSYNC_NONBLOCKING
static inline void csync_speculation_barrier(void) {
#if defined(__arm64__) || defined(__aarch64__)
#if defined(__ARM_FEATURE_SB)
    __asm__ volatile("sb" ::: "memory");
#else
    __asm__ volatile("dsb sy\n\tisb sy" ::: "memory");
#endif
#elif defined(__x86_64__)
    __asm__ volatile("lfence" ::: "memory");
#endif
}

/// ARM64 low-power Wait-For-Event hint (`wfe`).
CSYNC_NONALLOCATING CSYNC_NONBLOCKING
static inline void csync_wfe(void) {
#if defined(__arm64__) || defined(__aarch64__)
    __asm__ volatile("wfe" ::: "memory");
#elif defined(__x86_64__)
    __asm__ volatile("pause" ::: "memory");
#endif
}

/// Fast 1-cycle unprivileged hardware counter for spin-backoff jitter (`cntvct_el0` on ARM64).
CSYNC_NONALLOCATING CSYNC_NONBLOCKING
static inline uint64_t csync_cycle_jitter(void) {
#if defined(__arm64__) || defined(__aarch64__)
    uint64_t v = 0;
    __asm__ volatile("mrs %0, cntvct_el0" : "=r"(v));
    return v;
#elif defined(__x86_64__)
    uint32_t lo = 0, hi = 0;
    __asm__ volatile("rdtsc" : "=a"(lo), "=d"(hi));
    return ((uint64_t)hi << 32) | lo;
#else
    return 0;
#endif
}

#ifdef __cplusplus
}
#endif

#endif // CSYNC_H
