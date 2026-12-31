// One thread at a time.

/// Something that one thread at a time can have. ``Locked`` puts a value behind it, which is how to use one.
///
/// Conform to it to give ``Locked`` another way of waiting.
public protocol RawLock: ~Copyable {
    init()
    borrowing func lock()
    borrowing func tryLock() -> Bool
    /// Only for the thread that has it.
    borrowing func unlock()
}

/// A value that one thread at a time can use. Its usual names are ``Mutex`` and ``FastMutex``, which differ in how threads wait.
///
/// ```swift
/// final class Names: Sendable {
///     private let all = Mutex<[Int: String]>([:])
///     func set(_ name: String, for id: Int) { all.withLock { $0[id] = name } }
/// }
/// ```
///
/// A thread that takes it again while it has it waits for itself, for ever.
@frozen @_staticExclusiveOnly
public struct Locked<Lock: RawLock & ~Copyable, Value: ~Copyable>: ~Copyable {
    @usableFromInline let raw: Lock
    @usableFromInline let cell: Cell<Value>

    @_transparent public init(_ initialValue: consuming sending Value) {
        raw = Lock()
        cell = Cell(initialValue)
    }

    /// Runs `body` with the value while no other thread can use it.
    @_transparent public borrowing func withLock<Result: ~Copyable, Failure: Error>(
        _ body: (inout sending Value) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result {
        raw.lock()
        defer { raw.unlock() }
        let address = unsafe cell.address
        return try unsafe body(&address.pointee)
    }

    /// Runs `body` with the value, or returns `nil` at once if another thread uses it.
    @_transparent public borrowing func withLockIfAvailable<Result: ~Copyable, Failure: Error>(
        _ body: (inout sending Value) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result? {
        guard raw.tryLock() else { return nil }
        defer { raw.unlock() }
        let address = unsafe cell.address
        return try unsafe body(&address.pointee)
    }
}

extension Locked: @unchecked Sendable where Lock: ~Copyable, Value: ~Copyable {}

// MARK: - The system's lock

/// The lock to use unless there is a reason not to. Whoever waits lends the thread that has it its priority, so nothing important waits for something that
/// isn't running.
///
/// It takes 4 bytes in front of the value, also in Embedded Swift, where the standard library's takes 64.
public typealias Mutex<Value: ~Copyable> = Locked<UnfairLock, Value>

/// `os_unfair_lock`.
@frozen @_staticExclusiveOnly
public struct UnfairLock: RawLock, ~Copyable {
    @usableFromInline let word = Atomic<UInt32>(0)

    @_transparent public init() {}
    @_transparent public borrowing func tryLock() -> Bool { unsafe os_unfair_lock_trylock(word.address) }
    @_transparent public borrowing func lock() { unsafe os_unfair_lock_lock(word.address) }
    @_transparent public borrowing func unlock() { unsafe os_unfair_lock_unlock(word.address) }
}

// Called directly, without a function of ours in between.
@_extern(c) @usableFromInline func os_unfair_lock_lock(_ lock: UnsafeMutablePointer<UInt32>)
@_extern(c) @usableFromInline func os_unfair_lock_trylock(_ lock: UnsafeMutablePointer<UInt32>) -> Bool
@_extern(c) @usableFromInline func os_unfair_lock_unlock(_ lock: UnsafeMutablePointer<UInt32>)

// MARK: - A lock without the system

/// A lock for a few threads of the same priority that hold it for a moment. With two of them it is twice as fast as ``Mutex``.
///
/// Nobody lends anybody priority. Never share one between the main thread and work in the background.
public typealias FastMutex<Value: ~Copyable> = Locked<FastLock, Value>

/// One word that is changed in place. A thread that finds it taken looks a few more times before it goes to sleep.
@frozen @_staticExclusiveOnly
public struct FastLock: RawLock, ~Copyable {
    // 0: free, 1: taken, 2: taken, and somebody may sleep.
    @usableFromInline let state = Atomic<UInt32>(0)
    @usableFromInline let asleep = Atomic<UInt32>(0)

    @_transparent public init() {}

    @_transparent public borrowing func tryLock() -> Bool {
        state.compareExchange(expected: 0, desired: 1, successOrdering: .acquiring, failureOrdering: .relaxed).exchanged
    }

    @_transparent public borrowing func lock() { if _slowPath(!tryLock()) { wait() } }

    @_transparent public borrowing func unlock() {
        if _slowPath(state.exchange(0, ordering: .releasing) == 2) { state.wakeOne() }
    }

    @usableFromInline @inline(never) borrowing func wait() {
        // Threads that look at the same time are in each other's way, so not all do, and not all in the same rhythm.
        if state.load(ordering: .relaxed) != 2 || asleep.load(ordering: .relaxed) < 4 {
            let pauses = 8 + Int(HardwareSync.cycleJitter() & 7)
            for _ in 0..<20 {
                let now = state.load(ordering: .relaxed)
                if now == 0 && tryLock() { return }
                if now == 2 { break }
                for _ in 0..<pauses { HardwareSync.pause() }
            }
        }
        // Whoever slept doesn't know whether others still do, so it always leaves a 2.
        guard state.exchange(2, ordering: .acquiring) != 0 else { return }
        asleep.wrappingAdd(1, ordering: .relaxed)
        repeat { state.wait(whileEqualTo: 2) } while state.exchange(2, ordering: .acquiring) != 0
        asleep.wrappingSubtract(1, ordering: .relaxed)
    }
}
