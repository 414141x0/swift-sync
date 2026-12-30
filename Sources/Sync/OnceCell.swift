// Sync/OnceCell.swift
// Lock-free 1-instruction `ldapr` write-once lazy cell for ANY `Value: ~Copyable` (structs,
// InlineArrays, lookup tables, crypto contexts, classes) — zero heap box, zero lock on read.

/// A thread-safe, write-once inline cell that initializes any `~Copyable` value lazily at most once.
///
/// Unlike ``AtomicLazyReference`` (which only supports heap-allocated classes), `OnceCell` stores
/// `Value` inline with zero heap allocation. Once initialized, reads take a single ARMv8.3 `ldapr`
/// load with zero locking and zero cache-line writes.
///
/// If an initializer throws, the cell resets to uninitialized and wakes waiting threads so another
/// caller can retry.
@frozen
@_staticExclusiveOnly
public struct OnceCell<Value: ~Copyable>: ~Copyable {
    @usableFromInline internal static var empty: UInt32 { 0 }
    @usableFromInline internal static var initializing: UInt32 { 1 }
    @usableFromInline internal static var ready: UInt32 { 2 }

    @usableFromInline internal let _state = Atomic<UInt32>(0)
    @usableFromInline internal let _storage = _UninitializedSyncCell<Value>()

    /// Creates an empty, uninitialized cell.
    @_transparent
    public init() {}

    deinit {
        if _state.load(ordering: .acquiring) == Self.ready {
            unsafe _storage._address.deinitialize(count: 1)
        }
    }

    /// Whether the cell currently holds an initialized value.
    @_transparent
    public var isInitialized: Bool {
        _state.load(ordering: .acquiring) == Self.ready
    }

    /// Borrows the stored value if already initialized, or returns `nil` without blocking.
    @_transparent
    public borrowing func withValueIfInitialized<Result: ~Copyable, E: Error>(
        _ body: (borrowing Value) throws(E) -> sending Result
    ) throws(E) -> sending Result? {
        guard _state.load(ordering: .acquiring) == Self.ready else { return nil }
        return try unsafe body(_storage._address.pointee)
    }

    /// Borrows the stored value, initializing it once with `make` if empty.
    ///
    /// Concurrent callers block via `os_sync_wait_on_address` until initialization completes.
    /// If `make` throws, the cell remains empty and wakes any waiting callers.
    @_transparent
    public borrowing func withValue<Result: ~Copyable, InitError: Error, BodyError: Error>(
        initializingWith make: () throws(InitError) -> sending Value,
        _ body: (borrowing Value) throws(BodyError) -> sending Result
    ) throws -> sending Result {
        if _slowPath(_state.load(ordering: .acquiring) != Self.ready) {
            try _initializeSlow(make)
        }
        return try unsafe body(_storage._address.pointee)
    }

    /// Initializes the cell with `make` if not already initialized, without reading it back.
    public borrowing func ensureInitialized<E: Error>(_ make: () throws(E) -> sending Value) throws(E) {
        if _fastPath(_state.load(ordering: .acquiring) == Self.ready) { return }
        try _initializeSlow(make)
    }

    @usableFromInline
    @inline(never)
    internal borrowing func _initializeSlow<E: Error>(_ make: () throws(E) -> sending Value) throws(E) {
        while true {
            let st = _state.load(ordering: .acquiring)
            if st == Self.ready { return }
            if st == Self.empty {
                if _state.compareExchange(
                    expected: Self.empty,
                    desired: Self.initializing,
                    successOrdering: .acquiring,
                    failureOrdering: .relaxed
                ).exchanged {
                    do throws(E) {
                        let value = try make()
                        unsafe _storage._address.initialize(to: value)
                        _state.store(Self.ready, ordering: .releasing)
                        _state.wakeAll()
                        return
                    } catch {
                        _state.store(Self.empty, ordering: .releasing)
                        _state.wakeAll()
                        throw error
                    }
                }
                continue
            }
            _ = _state.wait(whileEqualTo: Self.initializing)
        }
    }
}

extension OnceCell: @unchecked Sendable where Value: Sendable & ~Copyable {}

extension OnceCell where Value: Copyable & Sendable {
    /// Returns the stored value, initializing it once with `make` if empty.
    @_transparent
    public borrowing func getOrInitialize<E: Error>(_ make: () throws(E) -> Value) throws(E) -> Value {
        if _slowPath(_state.load(ordering: .acquiring) != Self.ready) {
            try _initializeSlow { () throws(E) -> sending Value in try make() }
        }
        return unsafe _storage._address.pointee
    }
}
