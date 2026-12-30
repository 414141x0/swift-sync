// Sync/RWLock.swift
// Compact 12-byte writer-preferred futex read-write lock (`os_sync_wait_on_address`).
// 16x smaller than `pthread_rwlock_t` (200 bytes), zero init/destroy syscalls, borrowing readers.

/// A compact, writer-preferred read-write lock protecting an inline `~Copyable` value.
///
/// - **Multiple concurrent readers**: ``withReadLock(_:)`` grants shared immutable `borrowing Value`
///   access to any number of threads concurrently.
/// - **Writer preference (no writer starvation)**: Once a writer queues, new readers wait until the
///   writer finishes, preventing unbounded writer delay under heavy read traffic.
/// - **12-byte inline header**: 16× smaller than POSIX `pthread_rwlock_t` (200 bytes) with zero
///   heap allocation and zero `deinit` syscall cost.
@frozen
@_staticExclusiveOnly
public struct RWLock<Value: Sendable & ~Copyable>: ~Copyable {
    @usableFromInline internal static var readerMask: UInt32 { 0x3FFF_FFFF }
    @usableFromInline internal static var writerWaitingBit: UInt32 { 0x4000_0000 }
    @usableFromInline internal static var writerLockedBit: UInt32 { 0x8000_0000 }

    @usableFromInline internal let _state = Atomic<UInt32>(0)
    @usableFromInline internal let _waitingWriters = Atomic<UInt32>(0)
    @usableFromInline internal let _writerEpoch = Atomic<UInt32>(0)
    @usableFromInline internal let _value: _SyncCell<Value>

    /// Creates a read-write lock protecting `initialValue`.
    @_transparent
    public init(_ initialValue: consuming Value) {
        self._value = _SyncCell(initialValue)
    }

    @usableFromInline
    @_transparent
    internal borrowing func _tryReadLock() -> Bool {
        // Optimistic single-instruction ARMv8.1 LSE `ldadda` (zero CAS retry loop under 8-core reads!).
        let old = _state.wrappingAdd(1, ordering: .acquiring).oldValue
        if _fastPath((old & (Self.writerLockedBit | Self.writerWaitingBit)) == 0 && (old & Self.readerMask) < Self.readerMask) {
            return true
        }
        _readUnlock()
        return false
    }

    @usableFromInline
    @inline(never)
    internal borrowing func _readLockSlow() {
        var spins = 16
        while true {
            let s = _state.load(ordering: .relaxed)
            if (s & (Self.writerLockedBit | Self.writerWaitingBit)) == 0 {
                if _tryReadLock() { return }
                continue
            }
            if spins > 0 {
                HardwareSync.pause()
                spins &-= 1
            } else {
                _ = _state.wait(whileEqualTo: s)
            }
        }
    }

    @usableFromInline
    @_transparent
    internal borrowing func _readUnlock() {
        let prev = _state.wrappingSubtract(1, ordering: .releasing).oldValue
        if _slowPath((prev & Self.readerMask) == 1 && (prev & Self.writerWaitingBit) != 0) {
            _writerEpoch.wrappingAdd(1, ordering: .releasing)
            _writerEpoch.wakeOne()
        }
    }

    @usableFromInline
    @inline(never)
    internal borrowing func _writeLockSlow() {
        _waitingWriters.wrappingAdd(1, ordering: .acquiringAndReleasing)
        var spins = 16
        while true {
            let epoch = _writerEpoch.load(ordering: .acquiring)
            let s = _state.load(ordering: .relaxed)
            if (s & (Self.writerLockedBit | Self.readerMask)) == 0 {
                let remaining = _waitingWriters.load(ordering: .relaxed)
                let desired = Self.writerLockedBit | (remaining > 1 ? Self.writerWaitingBit : 0)
                if _state.compareExchange(
                    expected: s,
                    desired: desired,
                    successOrdering: .acquiring,
                    failureOrdering: .relaxed
                ).exchanged {
                    if _waitingWriters.wrappingSubtract(1, ordering: .acquiringAndReleasing).newValue > 0 {
                        _state.bitwiseOr(Self.writerWaitingBit, ordering: .relaxed)
                    }
                    return
                }
                continue
            }
            if (s & Self.writerWaitingBit) == 0 {
                _state.bitwiseOr(Self.writerWaitingBit, ordering: .acquiringAndReleasing)
                continue
            }
            if spins > 0 {
                HardwareSync.pause()
                spins &-= 1
            } else {
                _ = _writerEpoch.wait(whileEqualTo: epoch)
            }
        }
    }

    @usableFromInline
    @_transparent
    internal borrowing func _writeUnlock() {
        // Use atomic bit-clear (`ldclrl`) rather than `.store` so speculative readers
        // transiently incrementing/decrementing the reader count never lose an update.
        if _slowPath(_waitingWriters.load(ordering: .acquiring) > 0) {
            _state.bitwiseAnd(~Self.writerLockedBit, ordering: .releasing)
            _writerEpoch.wrappingAdd(1, ordering: .releasing)
            _writerEpoch.wakeOne()
        } else {
            _state.bitwiseAnd(~(Self.writerLockedBit | Self.writerWaitingBit), ordering: .releasing)
            _state.wakeAll()
            if _slowPath(_waitingWriters.load(ordering: .acquiring) > 0) {
                _writerEpoch.wrappingAdd(1, ordering: .releasing)
                _writerEpoch.wakeOne()
            }
        }
    }

    /// Acquires shared read access and invokes `body` borrowing the protected value.
    @_transparent
    public borrowing func withReadLock<Result: ~Copyable, E: Error>(
        _ body: (borrowing Value) throws(E) -> sending Result
    ) throws(E) -> sending Result {
        if _slowPath(!_tryReadLock()) {
            _readLockSlow()
        }
        defer { _readUnlock() }
        return try unsafe body(_value._address.pointee)
    }

    /// Attempts to acquire shared read access without blocking. Returns `nil` if a writer holds or awaits the lock.
    @_transparent
    public borrowing func tryWithReadLock<Result: ~Copyable, E: Error>(
        _ body: (borrowing Value) throws(E) -> sending Result
    ) throws(E) -> sending Result? {
        guard _tryReadLock() else { return nil }
        defer { _readUnlock() }
        return try unsafe body(_value._address.pointee)
    }

    /// Acquires exclusive write access and invokes `body` with `inout` access to the protected value.
    @_transparent
    public borrowing func withWriteLock<Result: ~Copyable, E: Error>(
        _ body: (inout Value) throws(E) -> sending Result
    ) throws(E) -> sending Result {
        let (won, _) = _state.compareExchange(
            expected: 0,
            desired: Self.writerLockedBit,
            successOrdering: .acquiring,
            failureOrdering: .relaxed
        )
        if _slowPath(!won) {
            _writeLockSlow()
        }
        defer { _writeUnlock() }
        return try unsafe body(&_value._address.pointee)
    }

    /// Attempts to acquire exclusive write access without blocking. Returns `nil` if held by any reader or writer.
    @_transparent
    public borrowing func tryWithWriteLock<Result: ~Copyable, E: Error>(
        _ body: (inout Value) throws(E) -> sending Result
    ) throws(E) -> sending Result? {
        guard _state.compareExchange(
            expected: 0,
            desired: Self.writerLockedBit,
            successOrdering: .acquiring,
            failureOrdering: .relaxed
        ).exchanged else {
            return nil
        }
        defer { _writeUnlock() }
        return try unsafe body(&_value._address.pointee)
    }
}

// Unlike a mutex, it lets several threads read the value at once, so the value itself must be one that they may share.
extension RWLock: @unchecked Sendable where Value: ~Copyable {}
