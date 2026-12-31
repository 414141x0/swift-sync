// Many readers at once, or one writer.

public import CSync

/// A value that many threads read at the same time and few change.
///
/// A reader says that it is there on a line of memory that belongs to its core, and looks at a word that only writers change. So readers on different cores
/// share nothing that anybody writes, and reading takes the same few nanoseconds no matter how many do it.
///
/// ```swift
/// let routes = RWLock<[String: Int]>([:])
/// let port = routes.withReadLock { $0["home"] }
/// routes.withWriteLock { $0["home"] = 8080 }
/// ```
///
/// The first change after somebody read has to look at all cores' lines and wait until the readers are gone, which takes about a tenth of a microsecond when
/// there are none; changes in a row cost no more than with a ``Mutex``. Readers that wait for a writer lend it their priority. A writer can't lend readers its own, as it doesn't
/// know who they are, so don't read for long in the background what the main thread changes.
///
/// A thread that reads can't take the lock again, not even to read: a writer that came in between would wait for it, and it for the writer.
@frozen @_staticExclusiveOnly @safe
public struct RWLock<Value: Sendable & ~Copyable>: ~Copyable {
    // Who writes, and who can't read the quick way.
    @usableFromInline let writer = UnfairLock()
    // 0: readers have to go through `writer`, 1: they may come in, 2: as 0, and the writer sleeps until one leaves.
    @usableFromInline let state = Atomic<UInt32>(0)
    // Where its readers say that they are there.
    @usableFromInline let table = unsafe csync_reader_table()
    @usableFromInline let cell: Cell<Value>

    @_transparent public init(_ initialValue: consuming Value) { cell = Cell(initialValue) }

    // MARK: Reading

    /// Runs `body` with the value while no thread changes it.
    @_transparent public borrowing func withReadLock<Result: ~Copyable, Failure: Error>(
        _ body: (borrowing Value) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result {
        let place = unsafe enter()
        defer { unsafe leave(place) }
        return try unsafe body(cell.address.pointee)
    }

    /// Runs `body` with the value, or returns `nil` at once if a thread changes it.
    @_transparent public borrowing func withReadLockIfAvailable<Result: ~Copyable, Failure: Error>(
        _ body: (borrowing Value) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result? {
        let place: Place
        if let quick = unsafe enterQuickly() {
            unsafe place = quick
        } else {
            guard writer.tryLock() else { return nil }
            unsafe place = letReadersIn()
        }
        defer { unsafe leave(place) }
        return try unsafe body(cell.address.pointee)
    }

    // MARK: Writing

    /// Runs `body` with the value while no other thread reads or changes it.
    @_transparent public borrowing func withWriteLock<Result: ~Copyable, Failure: Error>(
        _ body: (inout Value) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result {
        writer.lock()
        defer { writer.unlock() }
        if state.load(ordering: .relaxed) != 0 { waitForReaders() }
        let address = unsafe cell.address
        return try unsafe body(&address.pointee)
    }

    /// Runs `body` with the value, or returns `nil` at once if another thread reads or changes it.
    @_transparent public borrowing func withWriteLockIfAvailable<Result: ~Copyable, Failure: Error>(
        _ body: (inout Value) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result? {
        guard writer.tryLock() else { return nil }
        defer { writer.unlock() }
        if state.load(ordering: .relaxed) != 0 && !keepReadersOut() { return nil }
        let address = unsafe cell.address
        return try unsafe body(&address.pointee)
    }

    // MARK: The readers' side

    /// Where a reader said that it is there, or `nil` if it holds `writer` instead.
    @usableFromInline typealias Place = UnsafeMutablePointer<UInt64>?

    @_transparent @usableFromInline var name: UInt64 { unsafe UInt64(UInt(bitPattern: state.address)) }

    @_transparent @usableFromInline borrowing func enter() -> Place {
        let place = unsafe csync_reader_places(table, csync_core())
        if _fastPath(unsafe UInt64.compareExchange(place, expected: 0, desired: name, weak: false, .sequentiallyConsistent, .relaxed).exchanged) {
            // The reader writes its place and then looks at the state, the writer the other way round, and all agree on the order.
            // So at least one of them sees the other.
            if _fastPath(state.load(ordering: .sequentiallyConsistent) == 1) { return unsafe place }
            unsafe leave(place)
        }
        return unsafe enterSlowly()
    }

    /// Finds a free place on this core's line and says there that somebody reads. Returns `nil` if there is none.
    @usableFromInline borrowing func takePlace() -> Place {
        let places = unsafe csync_reader_places(table, csync_core())
        for index in 0..<Int(csync_places_per_core) {
            let place = unsafe places + index
            if unsafe UInt64.compareExchange(place, expected: 0, desired: name, weak: false, .sequentiallyConsistent, .relaxed).exchanged { return unsafe place }
        }
        return nil
    }

    @usableFromInline borrowing func enterQuickly() -> Place {
        guard state.load(ordering: .relaxed) == 1, let place = unsafe takePlace() else { return nil }
        if state.load(ordering: .sequentiallyConsistent) == 1 { return unsafe place }
        unsafe leave(place)
        return nil
    }

    @usableFromInline @inline(never) borrowing func enterSlowly() -> Place {
        // Most changes are over sooner than a thread falls asleep.
        for _ in 0..<50 {
            if let place = unsafe enterQuickly() { return unsafe place }
            if state.load(ordering: .relaxed) != 1, writer.word.load(ordering: .relaxed) == 0, writer.tryLock() { return unsafe letReadersIn() }
            HardwareSync.pause()
        }
        writer.lock()
        return unsafe letReadersIn()
    }

    /// Opens the lock for readers, with `writer` in hand, and is the first of them.
    @usableFromInline borrowing func letReadersIn() -> Place {
        state.store(1, ordering: .releasing)
        // With a line full of other readers this one keeps `writer`, and is alone.
        guard let place = unsafe takePlace() else { return nil }
        writer.unlock()
        return unsafe place
    }

    @_transparent @usableFromInline borrowing func leave(_ place: Place) {
        guard let place = unsafe place else { return writer.unlock() }
        unsafe UInt64.store(place, 0, .sequentiallyConsistent)
        // The next reader at this place may be one of another lock, with a writer of its own that sleeps here. So all have to look.
        if _slowPath(state.load(ordering: .sequentiallyConsistent) == 2) { unsafe UInt64._wake(place, all: true) }
    }

    // MARK: The writer's side

    /// Whether a reader said at `index` that it is there.
    @inline(__always) borrowing func isRead(_ core: Int, _ index: Int) -> Bool {
        unsafe UInt64.load(csync_reader_places(table, UInt32(truncatingIfNeeded: core)) + index, .acquiring) == name
    }

    /// Lets no more readers in and waits for those that are. Whoever calls it has `writer`.
    @usableFromInline @inline(never) borrowing func waitForReaders() {
        state.store(0, ordering: .sequentiallyConsistent)
        atomicMemoryFence(ordering: .sequentiallyConsistent)
        for core in 0..<Int(csync_core_count) {
            for index in 0..<Int(csync_places_per_core) {
                var looks = 0
                while isRead(core, index) {
                    looks += 1
                    if looks < 100 { HardwareSync.pause(); continue }
                    state.store(2, ordering: .sequentiallyConsistent)
                    atomicMemoryFence(ordering: .sequentiallyConsistent)
                    _ = unsafe UInt64._wait(csync_reader_places(table, UInt32(truncatingIfNeeded: core)) + index, name, .max)
                }
            }
        }
        state.store(0, ordering: .relaxed)
    }

    /// Lets no more readers in if there are none. Whoever calls it has `writer`.
    @usableFromInline @inline(never) borrowing func keepReadersOut() -> Bool {
        state.store(0, ordering: .sequentiallyConsistent)
        atomicMemoryFence(ordering: .sequentiallyConsistent)
        for core in 0..<Int(csync_core_count) {
            for index in 0..<Int(csync_places_per_core) where isRead(core, index) {
                state.store(1, ordering: .releasing)
                return false
            }
        }
        return true
    }
}

// Several threads read the value at once, so it has to be one that they may share.
extension RWLock: @unchecked Sendable where Value: ~Copyable {}
