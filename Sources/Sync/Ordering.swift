// Sync/Ordering.swift
// Memory ordering vocabulary, hardware memory fences, and ARM64/Apple Silicon spin & barrier hints.

import Builtin
public import CSync

/// Memory ordering semantics for atomic load operations.
@frozen
public enum AtomicLoadOrdering: UInt8, Sendable, Hashable {
    /// Atomicity only; imposes no ordering on other memory accesses.
    case relaxed = 0
    /// Synchronizes with a releasing store or update (ARMv8.3 `ldapr` on Apple Silicon).
    case acquiring = 2
    /// Acquiring load participating in a single total sequentially consistent order (`ldar`).
    case sequentiallyConsistent = 5
}

/// Memory ordering semantics for atomic store operations.
@frozen
public enum AtomicStoreOrdering: UInt8, Sendable, Hashable {
    /// Atomicity only; imposes no ordering on other memory accesses.
    case relaxed = 0
    /// Makes all prior memory writes visible to any acquiring load reading this value (`stlr`).
    case releasing = 3
    /// Releasing store participating in a single total sequentially consistent order (`stlr`).
    case sequentiallyConsistent = 5
}

/// Memory ordering semantics for atomic read-modify-write operations and fences.
@frozen
public enum AtomicUpdateOrdering: UInt8, Sendable, Hashable {
    /// Atomicity only; imposes no ordering on other memory accesses.
    case relaxed = 0
    /// Acquiring read-modify-write (`ldadda` / `swpa` / `casa`).
    case acquiring = 2
    /// Releasing read-modify-write (`ldaddl` / `swpl` / `casl`).
    case releasing = 3
    /// Both acquiring and releasing (`ldaddal` / `swpal` / `casal`).
    case acquiringAndReleasing = 4
    /// Acquiring-and-releasing update in a single total sequentially consistent order.
    case sequentiallyConsistent = 5

    @usableFromInline
    @_transparent
    internal var defaultFailureOrdering: AtomicLoadOrdering {
        switch self {
        case .relaxed, .releasing: return .relaxed
        case .acquiring, .acquiringAndReleasing: return .acquiring
        case .sequentiallyConsistent: return .sequentiallyConsistent
        }
    }
}

/// Establishes a hardware memory barrier without being attached to a specific atomic variable.
@inline(__always)
public func atomicMemoryFence(ordering: AtomicUpdateOrdering) {
    switch ordering {
    case .relaxed:
        return
    case .acquiring:
        Builtin.fence_acquire()
    case .releasing:
        Builtin.fence_release()
    case .acquiringAndReleasing:
        Builtin.fence_acqrel()
    case .sequentiallyConsistent:
        Builtin.fence_seqcst()
    }
}

/// Hardware synchronization hints, Apple Silicon topology constants, and speculation barriers.
public enum HardwareSync {
    /// Native L1/L2 hardware cache-line size in bytes (`128` on Apple Silicon ARM64, `64` on x86_64).
    #if arch(arm64) || arch(arm64_32)
    public static let cacheLineSize: Int = 128
    #else
    public static let cacheLineSize: Int = 64
    #endif

    /// Yields the CPU execution pipeline briefly inside a bounded spin-wait loop (`isb sy` on Apple Silicon).
    @_transparent
    public static func pause() {
        csync_pause()
    }

    /// Emits an ARMv8.5 Speculation Barrier (`sb`), preventing speculative execution past this point.
    @_transparent
    public static func speculationBarrier() {
        csync_speculation_barrier()
    }

    /// Emits an ARM64 low-power Wait-For-Event hint (`wfe`).
    @_transparent
    public static func waitForEvent() {
        csync_wfe()
    }

    /// Reads the unprivileged 1-cycle hardware counter (`cntvct_el0` on ARM64) for spin-backoff jitter.
    @_transparent
    public static func cycleJitter() -> UInt64 {
        csync_cycle_jitter()
    }
}
