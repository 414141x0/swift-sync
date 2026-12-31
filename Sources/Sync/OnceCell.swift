// Something that is made once.

/// A place for a value that is made by whoever needs it first, and then only read.
///
/// It is stored in place, whatever it is, and reading it is one load.
///
/// ```swift
/// let table = OnceCell<[UInt32]>()
/// let row = table.getOrInitialize { makeTable() }[7]
/// ```
///
/// If making it fails, the place stays empty and the next one tries. If what makes it asks for it, that waits for ever.
@frozen @_staticExclusiveOnly
public struct OnceCell<Value: ~Copyable>: ~Copyable {
    // 0: empty, 1: somebody makes it, 2: it is there.
    @usableFromInline let state = Atomic<UInt32>(0)
    @usableFromInline let cell = EmptyCell<Value>()

    @_transparent public init() {}

    @inlinable deinit { if isInitialized { unsafe cell.address.deinitialize(count: 1) } }

    @_transparent public var isInitialized: Bool { state.load(ordering: .acquiring) == 2 }

    /// Runs `body` with the value, or returns `nil` if there is none yet.
    @_transparent public borrowing func withValueIfInitialized<Result: ~Copyable, Failure: Error>(
        _ body: (borrowing Value) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result? {
        guard isInitialized else { return nil }
        return try unsafe body(cell.address.pointee)
    }

    /// Runs `body` with the value, which `make` makes if there is none yet.
    @_transparent public borrowing func withValue<Result: ~Copyable, Failure: Error>(
        initializingWith make: () throws(Failure) -> sending Value, _ body: (borrowing Value) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result {
        try ensureInitialized(make)
        return try unsafe body(cell.address.pointee)
    }

    /// Makes the value if there is none yet.
    @_transparent public borrowing func ensureInitialized<Failure: Error>(_ make: () throws(Failure) -> sending Value) throws(Failure) {
        if _slowPath(!isInitialized) { try initialize(make) }
    }

    @inlinable @inline(never) borrowing func initialize<Failure: Error>(_ make: () throws(Failure) -> sending Value) throws(Failure) {
        while true {
            let outcome = state.compareExchange(expected: 0, desired: 1, ordering: .acquiring)
            if outcome.original == 2 { return }
            guard outcome.exchanged else { state.wait(whileEqualTo: 1); continue }
            do throws(Failure) {
                unsafe cell.address.initialize(to: try make())
                state.store(2, ordering: .releasing)
                return state.wakeAll()
            } catch {
                state.store(0, ordering: .releasing)
                state.wakeAll()
                throw error
            }
        }
    }
}

extension OnceCell: @unchecked Sendable where Value: Sendable & ~Copyable {}

extension OnceCell where Value: Sendable {
    /// The value, which `make` makes if there is none yet.
    @_transparent public borrowing func getOrInitialize<Failure: Error>(_ make: () throws(Failure) -> Value) throws(Failure) -> Value {
        try ensureInitialized { () throws(Failure) -> sending Value in try make() }
        return unsafe cell.address.pointee
    }
}
