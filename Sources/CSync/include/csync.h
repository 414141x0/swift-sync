// What Swift can't say itself: atomic instructions, a few hints to the processor, and the system's calls for waiting.
// All of it is inline or a single call. `Tools/audit.sh` compiles it with bounds safety and every warning as an error.

#ifndef CSYNC_H
#define CSYNC_H

#include <ptrcheck.h>
#include <pthread.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define CSYNC_INLINE static inline __attribute__((always_inline))

#ifdef __cplusplus
extern "C" {
#endif

#pragma clang assume_nonnull begin

// MARK: - Atomic instructions

// The numbers that `csync_update…` takes. Swift always passes constants, so that one instruction is what remains.
enum {
    csync_exchange, csync_add, csync_subtract, csync_and, csync_or, csync_xor,
    csync_signed_min, csync_signed_max, csync_unsigned_min, csync_unsigned_max,
};

// `order` is one of `__ATOMIC_RELAXED` … `__ATOMIC_SEQ_CST`.
#define CSYNC_ATOMIC(bits, type, signed_type)                                                                          \
    typedef struct { type original; bool exchanged; } csync_outcome##bits;                                             \
    CSYNC_INLINE type csync_load##bits(const type *__single from, int order) { return __atomic_load_n(from, order); }  \
    CSYNC_INLINE void csync_store##bits(type *__single to, type value, int order) { __atomic_store_n(to, value, order); } \
    CSYNC_INLINE type csync_update##bits(type *__single at, int operation, type value, int order) {                    \
        switch (operation) {                                                                                           \
        case csync_add: return __atomic_fetch_add(at, value, order);                                                   \
        case csync_subtract: return __atomic_fetch_sub(at, value, order);                                              \
        case csync_and: return __atomic_fetch_and(at, value, order);                                                   \
        case csync_or: return __atomic_fetch_or(at, value, order);                                                     \
        case csync_xor: return __atomic_fetch_xor(at, value, order);                                                   \
        case csync_signed_min: return (type)__atomic_fetch_min((signed_type *__single)at, (signed_type)value, order);  \
        case csync_signed_max: return (type)__atomic_fetch_max((signed_type *__single)at, (signed_type)value, order);  \
        case csync_unsigned_min: return __atomic_fetch_min(at, value, order);                                          \
        case csync_unsigned_max: return __atomic_fetch_max(at, value, order);                                          \
        default: return __atomic_exchange_n(at, value, order);                                                         \
        }                                                                                                              \
    }                                                                                                                  \
    CSYNC_INLINE csync_outcome##bits csync_compare_exchange##bits(                                                     \
        type *__single at, type expected, type desired, bool weak, int success, int failure) {                         \
        bool exchanged = weak ? __atomic_compare_exchange_n(at, &expected, desired, true, success, failure)            \
                              : __atomic_compare_exchange_n(at, &expected, desired, false, success, failure);          \
        return (csync_outcome##bits){ expected, exchanged };                                                           \
    }

CSYNC_ATOMIC(8, uint8_t, int8_t)
CSYNC_ATOMIC(16, uint16_t, int16_t)
CSYNC_ATOMIC(32, uint32_t, int32_t)
CSYNC_ATOMIC(64, uint64_t, int64_t)

// Swift doesn't see C's 128-bit integers, so they cross as two words.
typedef struct { _Alignas(16) uint64_t low; uint64_t high; } csync_pair;
typedef struct { csync_pair original; bool exchanged; } csync_outcome128;

CSYNC_INLINE unsigned __int128 csync_join(csync_pair pair) { return (unsigned __int128)pair.high << 64 | pair.low; }
CSYNC_INLINE csync_pair csync_split(unsigned __int128 value) { return (csync_pair){ (uint64_t)value, (uint64_t)(value >> 64) }; }

CSYNC_INLINE csync_pair csync_load128(const csync_pair *__single from, int order) {
    return csync_split(__atomic_load_n((const unsigned __int128 *__single)from, order));
}
CSYNC_INLINE void csync_store128(csync_pair *__single to, csync_pair value, int order) {
    __atomic_store_n((unsigned __int128 *__single)to, csync_join(value), order);
}
CSYNC_INLINE csync_outcome128 csync_compare_exchange128(
    csync_pair *__single at, csync_pair expected, csync_pair desired, bool weak, int success, int failure) {
    unsigned __int128 original = csync_join(expected);
    bool exchanged = __atomic_compare_exchange_n(
        (unsigned __int128 *__single)at, &original, csync_join(desired), weak, success, failure);
    return (csync_outcome128){ csync_split(original), exchanged };
}
CSYNC_INLINE csync_pair csync_exchange128(csync_pair *__single at, csync_pair value, int order) {
    return csync_split(__atomic_exchange_n((unsigned __int128 *__single)at, csync_join(value), order));
}

CSYNC_INLINE void csync_fence(int order) { __atomic_thread_fence(order); }

// MARK: - The processor

/// A short break between two looks at memory that another core is about to change.
CSYNC_INLINE void csync_pause(void) {
#if defined(__arm64__)
    __asm__ volatile("isb sy" ::: "memory");
#elif defined(__x86_64__)
    __asm__ volatile("pause" ::: "memory");
#endif
}

/// Nothing after this runs on a guess.
CSYNC_INLINE void csync_speculation_barrier(void) {
#if defined(__ARM_FEATURE_SB)
    __asm__ volatile("sb" ::: "memory");
#elif defined(__arm64__)
    __asm__ volatile("dsb sy\n\tisb sy" ::: "memory");
#elif defined(__x86_64__)
    __asm__ volatile("lfence" ::: "memory");
#endif
}

CSYNC_INLINE void csync_wait_for_event(void) {
#if defined(__arm64__)
    __asm__ volatile("wfe" ::: "memory");
#elif defined(__x86_64__)
    __asm__ volatile("pause" ::: "memory");
#endif
}

/// A number that differs from one moment, and so from one thread, to the next.
CSYNC_INLINE uint64_t csync_ticks(void) {
#if defined(__arm64__)
    uint64_t ticks;
    __asm__ volatile("mrs %0, cntvct_el0" : "=r"(ticks));
    return ticks;
#else
    return __builtin_readcyclecounter();
#endif
}

/// The core that this thread runs on, or did a moment ago. Only ever a hint: the thread may be on another one before the caller sees it.
/// This is where the system's `pthread_cpu_number_np` has it from as well; without the call it takes a quarter of the time.
CSYNC_INLINE uint32_t csync_core(void) {
#if defined(__arm64__)
    uint64_t thread;
    __asm__ volatile("mrs %0, TPIDR_EL0" : "=r"(thread));
    return (uint32_t)(thread & 0xfff);
#else
    size_t core = 0;
    pthread_cpu_number_np(&core);
    return (uint32_t)core;
#endif
}

// MARK: - Who reads what

enum { csync_core_count = 32, csync_places_per_core = 8, csync_table_count = csync_core_count * 128 / 8 };

/// Where the threads that read under an `RWLock` say so: a line of memory for each core, with the addresses of the locks.
/// As many cores as there are lines never touch each other's; with more, some share one, which is slower and just as right.
extern _Alignas(128) uint64_t csync_readers[csync_table_count];

/// Each lock remembers the table it began with: a program and its plug-in may both have a copy of this code, and so a table each.
CSYNC_INLINE uint64_t *__counted_by(csync_table_count) csync_reader_table(void) { return csync_readers; }

CSYNC_INLINE uint64_t *__counted_by(csync_places_per_core) csync_reader_places(uint64_t *__counted_by(csync_table_count) table, uint32_t core) {
    return table + core % csync_core_count * (128 / 8);
}

// MARK: - Waiting

/// Sleeps as long as `address` has `expected` in it. Returns 0 or the number of an error; `ETIMEDOUT` is the one that matters.
int32_t csync_wait32(uint32_t *__single address, uint32_t expected, uint64_t nanoseconds);
int32_t csync_wait64(uint64_t *__single address, uint64_t expected, uint64_t nanoseconds);
void csync_wake32(uint32_t *__single address, bool all);
void csync_wake64(uint64_t *__single address, bool all);

// MARK: - Memory

/// Nanoseconds of a clock that never goes back.
uint64_t csync_now(void);

// Pages of zeros from the system, files as memory, and how both go back. `NULL` if there are none.
void *__sized_by_or_null(size) _Nullable csync_pages(size_t size);
void *_Nullable csync_map(const char *__null_terminated path, size_t *__single size);
void csync_give_back(void *__sized_by(size) start, size_t size);

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif
