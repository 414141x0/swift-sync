// What other threads may see of the memory around an atomic operation. The numbers are those of C.

public import CSync

/// What a load promises about the memory that is read after it.
@frozen public struct AtomicLoadOrdering: Hashable, Sendable, CustomStringConvertible {
    @usableFromInline let order: Int32
    @_transparent @usableFromInline init(order: Int32) { self.order = order }

    /// Nothing but that the value itself is whole.
    @_transparent public static var relaxed: Self { Self(order: 0) }
    /// All that a thread wrote before it stored this value with `releasing` can be seen from here on.
    @_transparent public static var acquiring: Self { Self(order: 2) }
    /// As `acquiring`, and all threads agree on the order of all such operations.
    @_transparent public static var sequentiallyConsistent: Self { Self(order: 5) }

    public var description: String { name(ofOrder: order) }
}

/// What a store promises about the memory that was written before it.
@frozen public struct AtomicStoreOrdering: Hashable, Sendable, CustomStringConvertible {
    @usableFromInline let order: Int32
    @_transparent @usableFromInline init(order: Int32) { self.order = order }

    /// Nothing but that the value itself is whole.
    @_transparent public static var relaxed: Self { Self(order: 0) }
    /// All that was written before can be seen by whoever loads this value with `acquiring`.
    @_transparent public static var releasing: Self { Self(order: 3) }
    /// As `releasing`, and all threads agree on the order of all such operations.
    @_transparent public static var sequentiallyConsistent: Self { Self(order: 5) }

    public var description: String { name(ofOrder: order) }
}

/// What an operation that loads and stores in one step promises about the memory around it.
@frozen public struct AtomicUpdateOrdering: Hashable, Sendable, CustomStringConvertible {
    @usableFromInline let order: Int32
    @_transparent @usableFromInline init(order: Int32) { self.order = order }

    /// Nothing but that the value itself is whole. Enough for a counter.
    @_transparent public static var relaxed: Self { Self(order: 0) }
    /// All that was written before the value was stored with `releasing` can be seen from here on. For taking a lock.
    @_transparent public static var acquiring: Self { Self(order: 2) }
    /// All that was written before can be seen by whoever loads this value with `acquiring`. For giving a lock back.
    @_transparent public static var releasing: Self { Self(order: 3) }
    /// Both.
    @_transparent public static var acquiringAndReleasing: Self { Self(order: 4) }
    /// Both, and all threads agree on the order of all such operations.
    @_transparent public static var sequentiallyConsistent: Self { Self(order: 5) }

    /// What remains of it when nothing is stored.
    @_transparent @usableFromInline var onFailure: AtomicLoadOrdering {
        AtomicLoadOrdering(order: order == 3 ? 0 : order == 4 ? 2 : order)
    }

    public var description: String { name(ofOrder: order) }
}

private func name(ofOrder order: Int32) -> String {
    switch order {
    case 0: "relaxed"
    case 2: "acquiring"
    case 3: "releasing"
    case 4: "acquiringAndReleasing"
    default: "sequentiallyConsistent"
    }
}

/// Orders the memory around it as an operation with `ordering` would, without one.
@_transparent public func atomicMemoryFence(ordering: AtomicUpdateOrdering) {
    if ordering.order != 0 { csync_fence(ordering.order) }
}

/// What the processor offers to those who write locks of their own.
public enum HardwareSync {
    /// How many bytes one core takes from another at once. Two values that are closer than this slow each other down.
    public static var cacheLineSize: Int {
        #if arch(arm64)
        128
        #else
        64
        #endif
    }

    /// The core this thread ran on a moment ago. A hint for choosing among several places, never a proof of being alone there.
    @_transparent public static var currentCore: Int { Int(truncatingIfNeeded: csync_core()) }

    /// A short break between two looks at memory that another core is about to change.
    @_transparent public static func pause() { csync_pause() }

    /// Sleeps until another core sends an event or a few microseconds are over.
    @_transparent public static func waitForEvent() { csync_wait_for_event() }

    /// Lets nothing after it run on a guess, for code that handles secrets.
    @_transparent public static func speculationBarrier() { csync_speculation_barrier() }

    /// A number that differs from one moment, and so from one thread, to the next.
    @_transparent public static func cycleJitter() -> UInt64 { csync_ticks() }

    /// Nanoseconds since the machine was started, without the time that it slept. Embedded Swift has no clock of its own.
    public static var now: UInt64 { csync_now() }
}
