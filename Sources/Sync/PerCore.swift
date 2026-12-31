// A value for each core, so that threads that change it don't meet.

/// Values of which each thread uses the one that belongs to the core it runs on.
///
/// A number that all threads change wanders from core to core, and each of them waits for it; that is what makes shared counters, statistics, caches and lists
/// of free memory slow, with a lock and without. Here each core has its own, and they are put together when somebody asks.
///
/// ```swift
/// let hits = PerCore<Int> { 0 }
/// hits.withLocal { $0 += 1 }        // from any thread, as often as you like
/// print(hits.sum)
///
/// let spare = PerCore<[Buffer]> { [] }
/// let buffer = spare.withLocal { $0.popLast() } ?? Buffer()
/// ```
///
/// Between threads there is no promise which value they get, not even for one thread twice in a row, only that nobody else uses it at the same time. It is a
/// lock for each core, almost always free and almost always in the core's own cache.
///
/// It takes 128 bytes and the size of a ``FastMutex`` for each of 32 cores, 4.5 KB for a number, and allocates nothing.
@frozen @_staticExclusiveOnly
public struct PerCore<Value: ~Copyable>: ~Copyable {
    /// A value and the distance to the next one.
    @frozen @usableFromInline struct Place: ~Copyable {
        @usableFromInline let value: FastMutex<Value>
        @usableFromInline let gap = InlineArray<16, UInt64>(repeating: 0)
        @_transparent @usableFromInline init(_ value: consuming sending Value) { self.value = FastMutex(value) }
    }

    @usableFromInline let gap = InlineArray<16, UInt64>(repeating: 0)
    @usableFromInline let places: InlineArray<32, Place>

    /// Makes a value for each core with `make`.
    @inlinable public init(_ make: () -> sending Value) {
        places = InlineArray { _ in Place(make()) }
    }

    /// Runs `body` with a value that no other thread uses, most likely this core's.
    ///
    /// `body` can call it again and gets another value.
    @_transparent public borrowing func withLocal<Result: ~Copyable, Failure: Error>(
        _ body: (inout sending Value) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result {
        let core = HardwareSync.currentCore & 31
        let index = _fastPath(places[core].value.raw.tryLock()) ? core : takeAnother(core)
        defer { places[index].value.raw.unlock() }
        let address = unsafe places[index].value.cell.address
        return try unsafe body(&address.pointee)
    }

    /// Another thread has the value for `core`, so take the next that is free.
    @inlinable @inline(never) borrowing func takeAnother(_ core: Int) -> Int {
        for step in 1..<32 where places[(core + step) & 31].value.raw.tryLock() { return (core + step) & 31 }
        places[core].value.raw.lock()
        return core
    }

    /// Runs `body` with the first value that no other thread uses.
    ///
    /// For values that get better with use, like a cache, and work that takes a microsecond or more: a thread alone always gets the same one, whatever core it
    /// is on, and only as many are ever used as there are threads at the same time. For less work than that, ``withLocal(_:)`` is faster.
    @_transparent public borrowing func withFirstFree<Result: ~Copyable, Failure: Error>(
        _ body: (inout sending Value) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result {
        let index = _fastPath(places[0].value.raw.tryLock()) ? 0 : takeAnother(0)
        defer { places[index].value.raw.unlock() }
        let address = unsafe places[index].value.cell.address
        return try unsafe body(&address.pointee)
    }

    /// Runs `body` with each core's value, one after the other. Meanwhile other threads change the rest, so the whole isn't that of one moment.
    @inlinable public borrowing func forEach<Failure: Error>(_ body: (inout sending Value) throws(Failure) -> Void) throws(Failure) {
        for index in 0..<32 { try places[index].value.withLock { (value: inout sending Value) throws(Failure) in try body(&value) } }
    }
}

extension PerCore: @unchecked Sendable where Value: ~Copyable {}

extension PerCore where Value: AdditiveArithmetic & Sendable {
    /// All cores' values together. Exact when no thread changes them meanwhile.
    @inlinable public var sum: Value {
        var sum = Value.zero
        forEach { sum += $0 }
        return sum
    }
}
