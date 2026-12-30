# swift-sync

Pure Embedded Swift, Apple-Silicon-native synchronization library designed as a zero-dependency superset of Swift's `Synchronization` module.

## Highlights

- **Apple Silicon ISA Native (`apple-m1` / `apple-a15`+)**:
  - Single-instruction ARMv8.1 LSE atomics (`ldaddal`, `swpal`, `casal`, `ldsetal`, `ldclral`, `caspal`)
  - ARMv8.3 RCpc acquire loads (`ldapr`)
  - ARMv8.4 LSE2 128-bit single-copy atomic `WordPair` (`ldp`/`stp`)
  - ARMv8.5 speculation barrier (`sb`) and 1-cycle ARM64 `cntvct_el0` hardware backoff jitter
- **8× Smaller Inline Embedded `Mutex`**:
  - 8-byte depth-gated adaptive `os_unfair_lock` header (vs 64-byte Embedded stdlib PAL mutex), inline `os_unfair_lock_trylock` fast path, adaptive spin for light 2–4 thread contention, automatic kernel parking with full **XNU Priority Inheritance** under heavy 8+ thread contention, and zero `deinit` overhead.
- **Primitives Missing from Swift Stdlib**:
  - **`SeqLock<Value>`**: Lock-free, zero-write multi-core reads (>100× faster than `Mutex` under 8-core read concurrency) with memory-model-sound relaxed-atomic word transfer.
  - **`FastMutex<Value>`**: 8-byte pure user-space 3-state futex (`os_sync_wait_on_address`) with depth-gated spinning and hardware jitter for homogeneous same-QoS worker queues (up to 3× faster at 2–4 threads).
  - **`RWLock<Value>`**: 12-byte writer-preferred futex read-write lock (16× smaller than `pthread_rwlock_t`).
  - **`OnceCell<Value>`**: Lock-free 1-instruction `ldapr` lazy initialization for *any* `~Copyable` type (not just heap classes).
  - **`CacheAligned<Value>`**: 128-byte Apple Silicon L1/L2 cache-line isolation preventing false sharing.
  - **`Atomic<UInt32/UInt64>.wait` / `wakeOne` / `wakeAll`**: Direct kernel `os_sync_wait_on_address` futex operations.
  - **`Disconnected<Value>`**: SE-0414 disconnected-region ownership carrier.
- **Hardened Minimal C Layer (`CSync`, <120 LOC)**:
  - Compiled with `-fbounds-safety`, `-Wlifetime-safety`, `-Wfunction-effects`, `-ftrivial-auto-var-init=zero`, `-Wall -Wextra -Werror`, and zero heap allocation.
- **Zero Flag Leakage to Consumers**:
  - Downstream Swift & Embedded Swift targets only `import Sync` with plain `-strict-memory-safety` — no `BuiltinModule`, `RawLayout`, or `StaticExclusiveOnly` flags required.

## Usage

```swift
import Sync

// 1. Default shared mutable state (depth-gated adaptive + XNU Priority Inheritance)
let cache = Mutex<[String: Int]>([:])
cache.withLock { $0["key"] = 42 }

// 2. Read-mostly BitwiseCopyable state (>100x faster multi-core reads)
struct Timing: BitwiseCopyable, Sendable { var start: Double; var rate: Double }
let clock = SeqLock(Timing(start: 0, rate: 1))
let snapshot = clock.read()

// 3. 128-byte cache-line isolated atomics + kernel wait/wake
let signal = CacheAligned(Atomic<UInt32>(0))
signal.value.store(1, ordering: .releasing)
signal.value.wakeAll()
```

## Verify & Benchmark

```zsh
swift test
swift run -c release SyncBench
zsh Tools/audit.sh
```
