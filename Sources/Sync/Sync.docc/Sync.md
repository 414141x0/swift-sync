# ``Sync``

Pure Embedded Swift, Apple-Silicon-native synchronization primitives built for ARMv8.1 LSE,
ARMv8.3 `ldapr`, ARMv8.4 LSE2 128-bit atomicity, ARMv8.5 `sb`, and 128-byte L1/L2 cache lines.

## Overview

`Sync` is a zero-dependency superset of Swift's `Synchronization` module, backed by a minimal
(<120 LOC) Clang `-fbounds-safety` / `-Wlifetime-safety` / `-Wfunction-effects` C shim (`CSync`):

- **Progressive disclosure**: Start with ``Mutex`` (safe default with full XNU kernel Priority
  Inheritance), step up to ``FastMutex`` for same-QoS worker queues, ``RWLock`` for read-heavy
  mutable structures, ``SeqLock`` for zero-write multi-core reads (>100× faster than `Mutex`),
  ``OnceCell`` for lock-free lazy initialization of `~Copyable` values, or raw ``Atomic`` with
  direct kernel `wait`/`wake`.
- **Zero false sharing**: ``CacheAligned`` isolates hot atomics and locks onto dedicated 128-byte
  Apple Silicon cache lines.
- **Zero heap allocation**: Every lock, atomic, and cell lives inline inside its owning `struct`
  or `class` via `@_rawLayout` and `@_staticExclusiveOnly`.

## Topics

### Mutual Exclusion
- ``Mutex``
- ``FastMutex``
- ``RWLock``

### Lock-Free Read-Mostly & One-Time Initialization
- ``SeqLock``
- ``OnceCell``
- ``AtomicLazyReference``

### Hardware Atomics & Kernel Wait/Wake
- ``Atomic``
- ``AtomicRepresentable``
- ``WordPair``
- ``AtomicLoadOrdering``
- ``AtomicStoreOrdering``
- ``AtomicUpdateOrdering``
- ``atomicMemoryFence(ordering:)``

### Cache Isolation, Region Transfer & Hardware Hints
- ``CacheAligned``
- ``Portions``
- ``SharedMemory``
- ``SharedBytes``
- ``Disconnected``
- ``HardwareSync``
