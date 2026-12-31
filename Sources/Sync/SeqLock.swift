// Small values that are read without writing anything.

/// A small plain value that many threads read and few change: a clock, a position, settings.
///
/// Readers write nothing, not even that they are there. They look at a number before and after, and if a writer came in between, they read again. So any
/// number of cores have the value in their own caches at the same time.
///
/// ```swift
/// struct Timing: BitwiseCopyable, Sendable { var start, rate: Double }
/// let clock = SeqLock(Timing(start: 0, rate: 1))
/// clock.update { $0.rate = 2 }
/// let now = clock.read()
/// ```
@frozen @_staticExclusiveOnly
public struct SeqLock<Value: BitwiseCopyable & Sendable>: ~Copyable {
    @usableFromInline let writer = UnfairLock()
    // Odd while somebody writes.
    @usableFromInline let version = Atomic<UInt64>(0)
    @usableFromInline let cell: Cell<Value>

    @_transparent public init(_ initialValue: Value) { cell = Cell(initialValue) }

    /// The value as it was at one moment.
    @_transparent public borrowing func read() -> Value {
        let copy = EmptyCell<Value>()
        // A writer that isn't on a core now, maybe as others are more urgent, would keep us here for long. Waiting for its lock lends it our priority.
        for _ in 0..<200 {
            let before = version.load(ordering: .acquiring)
            guard _fastPath(before & 1 == 0) else { HardwareSync.pause(); continue }
            unsafe Self.copy(from: cell.address, to: copy.address)
            atomicMemoryFence(ordering: .acquiring)
            if _fastPath(version.load(ordering: .relaxed) == before) { return unsafe copy.address.pointee }
        }
        return readLocked()
    }

    @usableFromInline @inline(never) borrowing func readLocked() -> Value {
        writer.lock()
        defer { writer.unlock() }
        return unsafe cell.address.pointee
    }

    @_transparent public borrowing func write(_ newValue: Value) {
        writer.lock()
        defer { writer.unlock() }
        publish(newValue)
    }

    /// Changes the value. Readers see all of it or nothing.
    @_transparent public borrowing func update<Result, Failure: Error>(_ body: (inout Value) throws(Failure) -> Result) throws(Failure) -> Result {
        writer.lock()
        defer { writer.unlock() }
        var value = unsafe cell.address.pointee
        let result = try body(&value)
        publish(value)
        return result
    }

    @_transparent @usableFromInline borrowing func publish(_ value: Value) {
        let before = version.load(ordering: .relaxed)
        version.store(before &+ 1, ordering: .relaxed)
        atomicMemoryFence(ordering: .releasing)
        let copy = EmptyCell<Value>()
        unsafe copy.address.initialize(to: value)
        unsafe Self.copy(from: copy.address, to: cell.address)
        version.store(before &+ 2, ordering: .releasing)
    }

    /// Copies in atomic steps, as a reader may look while a writer writes. For one type it is a row of loads and stores.
    @_transparent @usableFromInline static func copy(from source: UnsafeMutablePointer<Value>, to target: UnsafeMutablePointer<Value>) {
        var done = 0
        if MemoryLayout<Value>.alignment >= 8 { unsafe copy(from: source, to: target, as: UInt64.self, &done) }
        if MemoryLayout<Value>.alignment >= 4 { unsafe copy(from: source, to: target, as: UInt32.self, &done) }
        if MemoryLayout<Value>.alignment >= 2 { unsafe copy(from: source, to: target, as: UInt16.self, &done) }
        unsafe copy(from: source, to: target, as: UInt8.self, &done)
    }

    @_transparent @usableFromInline static func copy<Part: AtomicStorage>(
        from source: UnsafeMutablePointer<Value>, to target: UnsafeMutablePointer<Value>, as part: Part.Type, _ done: inout Int
    ) {
        while done &+ MemoryLayout<Part>.size <= MemoryLayout<Value>.size {
            let from = unsafe UnsafeRawPointer(source).advanced(by: done).assumingMemoryBound(to: Part.self)
            let to = unsafe UnsafeMutableRawPointer(target).advanced(by: done).assumingMemoryBound(to: Part.self)
            unsafe Part.store(to, Part.load(from, .relaxed), .relaxed)
            done &+= MemoryLayout<Part>.size
        }
    }
}

extension SeqLock: @unchecked Sendable where Value: BitwiseCopyable & Sendable {}
