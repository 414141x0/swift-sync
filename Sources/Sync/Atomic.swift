// Sync/Atomic.swift
// Zero-overhead inline hardware atomics (8/16/32/64/128-bit ARMv8.1 LSE / ARMv8.3 LDAPR / ARMv8.4 LSE2),
// AtomicLazyReference, WordPair, and direct Darwin `os_sync_wait_on_address` futex wait/wake.

public import Builtin
import CSync

// MARK: - Protocol & Hardware Storage Types

/// A type that can be stored and operated on atomically in hardware.
public protocol AtomicRepresentable {
    associatedtype AtomicRepresentation

    static func encodeAtomicRepresentation(_ value: consuming Self) -> AtomicRepresentation
    static func decodeAtomicRepresentation(_ representation: consuming AtomicRepresentation) -> Self
}

@frozen @_alignment(1)
public struct _Atomic8BitStorage: Sendable {
    public var _storage: Builtin.Int8
    @_transparent public init(_ _builtin: Builtin.Int8) { self._storage = _builtin }
}

@frozen @_alignment(2)
public struct _Atomic16BitStorage: Sendable {
    public var _storage: Builtin.Int16
    @_transparent public init(_ _builtin: Builtin.Int16) { self._storage = _builtin }
}

@frozen @_alignment(4)
public struct _Atomic32BitStorage: Sendable {
    public var _storage: Builtin.Int32
    @_transparent public init(_ _builtin: Builtin.Int32) { self._storage = _builtin }
}

@frozen @_alignment(8)
public struct _Atomic64BitStorage: Sendable {
    public var _storage: Builtin.Int64
    @_transparent public init(_ _builtin: Builtin.Int64) { self._storage = _builtin }
}

@frozen @_alignment(16)
public struct _Atomic128BitStorage: Sendable {
    public var _storage: Builtin.Int128
    @_transparent public init(_ _builtin: Builtin.Int128) { self._storage = _builtin }
}

// MARK: - Atomic<Value>

/// An address-pinned, inline hardware atomic value supporting 8-, 16-, 32-, 64-, and 128-bit
/// lock-free operations with zero heap allocation.
///
/// On Apple Silicon (`apple-m1` / `apple-a15`+), operations compile directly to single hardware
/// instructions: ARMv8.3 `ldapr` for acquiring loads, ARMv8.1 LSE `ldaddal`/`swpal`/`casal`/`caspal`
/// for updates and 128-bit compare-exchange, and ARMv8.4 LSE2 128-bit atomic `ldp`/`stp`.
///
/// Prefer ``wrappingAdd(_:ordering:)`` / ``wrappingSubtract(_:ordering:)`` over ``add(_:ordering:)`` /
/// ``subtract(_:ordering:)`` for monotonic counters: wrapping operations compile to a single
/// ARMv8.1 LSE `ldadd` instruction (~4× faster under 8-core contention than a checked CAS loop).
@frozen
@_rawLayout(like: Value.AtomicRepresentation)
@_staticExclusiveOnly
public struct Atomic<Value: AtomicRepresentable>: ~Copyable {
    @usableFromInline
    @_transparent
    internal var _rawAddress: Builtin.RawPointer {
        Builtin.addressOfRawLayout(self)
    }

    @usableFromInline
    @_transparent
    internal var _address: UnsafeMutablePointer<Value.AtomicRepresentation> {
        unsafe UnsafeMutablePointer<Value.AtomicRepresentation>(_rawAddress)
    }

    /// Initializes an atomic variable with `initialValue`.
    @_transparent
    public init(_ initialValue: consuming Value) {
        unsafe _address.initialize(to: Value.encodeAtomicRepresentation(initialValue))
    }

    deinit {
        let old = unsafe Value.decodeAtomicRepresentation(_address.pointee)
        _ = consume old
        unsafe _address.deinitialize(count: 1)
    }
}

extension Atomic: @unchecked Sendable where Value: Sendable {}

// MARK: - 8-Bit Operations

extension Atomic where Value.AtomicRepresentation == _Atomic8BitStorage {
    @_transparent
    public borrowing func load(ordering: AtomicLoadOrdering) -> Value {
        let raw: Builtin.Int8 = switch ordering {
        case .relaxed: Builtin.atomicload_monotonic_Int8(_rawAddress)
        case .acquiring: Builtin.atomicload_acquire_Int8(_rawAddress)
        case .sequentiallyConsistent: Builtin.atomicload_seqcst_Int8(_rawAddress)
        }
        return Value.decodeAtomicRepresentation(_Atomic8BitStorage(raw))
    }

    @_transparent
    public borrowing func store(_ desired: consuming Value, ordering: AtomicStoreOrdering) {
        let raw = Value.encodeAtomicRepresentation(desired)._storage
        switch ordering {
        case .relaxed: Builtin.atomicstore_monotonic_Int8(_rawAddress, raw)
        case .releasing: Builtin.atomicstore_release_Int8(_rawAddress, raw)
        case .sequentiallyConsistent: Builtin.atomicstore_seqcst_Int8(_rawAddress, raw)
        }
    }

    @_transparent
    public borrowing func exchange(_ desired: consuming Value, ordering: AtomicUpdateOrdering) -> Value {
        let raw = Value.encodeAtomicRepresentation(desired)._storage
        let old: Builtin.Int8 = switch ordering {
        case .relaxed: Builtin.atomicrmw_xchg_monotonic_Int8(_rawAddress, raw)
        case .acquiring: Builtin.atomicrmw_xchg_acquire_Int8(_rawAddress, raw)
        case .releasing: Builtin.atomicrmw_xchg_release_Int8(_rawAddress, raw)
        case .acquiringAndReleasing: Builtin.atomicrmw_xchg_acqrel_Int8(_rawAddress, raw)
        case .sequentiallyConsistent: Builtin.atomicrmw_xchg_seqcst_Int8(_rawAddress, raw)
        }
        return Value.decodeAtomicRepresentation(_Atomic8BitStorage(old))
    }

    @_transparent
    public borrowing func compareExchange(
        expected: consuming Value,
        desired: consuming Value,
        ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        compareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.defaultFailureOrdering)
    }

    @_transparent
    public borrowing func compareExchange(
        expected: consuming Value,
        desired: consuming Value,
        successOrdering: AtomicUpdateOrdering,
        failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let e = Value.encodeAtomicRepresentation(expected)._storage
        let d = Value.encodeAtomicRepresentation(desired)._storage
        let (ov, won): (Builtin.Int8, Builtin.Int1) = switch (successOrdering, failureOrdering) {
        case (.relaxed, .relaxed): Builtin.cmpxchg_monotonic_monotonic_Int8(_rawAddress, e, d)
        case (.relaxed, .acquiring): Builtin.cmpxchg_acquire_acquire_Int8(_rawAddress, e, d)
        case (.relaxed, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int8(_rawAddress, e, d)
        case (.acquiring, .relaxed): Builtin.cmpxchg_acquire_monotonic_Int8(_rawAddress, e, d)
        case (.acquiring, .acquiring): Builtin.cmpxchg_acquire_acquire_Int8(_rawAddress, e, d)
        case (.acquiring, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int8(_rawAddress, e, d)
        case (.releasing, .relaxed): Builtin.cmpxchg_release_monotonic_Int8(_rawAddress, e, d)
        case (.releasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_Int8(_rawAddress, e, d)
        case (.releasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int8(_rawAddress, e, d)
        case (.acquiringAndReleasing, .relaxed): Builtin.cmpxchg_acqrel_monotonic_Int8(_rawAddress, e, d)
        case (.acquiringAndReleasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_Int8(_rawAddress, e, d)
        case (.acquiringAndReleasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int8(_rawAddress, e, d)
        case (.sequentiallyConsistent, .relaxed): Builtin.cmpxchg_seqcst_monotonic_Int8(_rawAddress, e, d)
        case (.sequentiallyConsistent, .acquiring): Builtin.cmpxchg_seqcst_acquire_Int8(_rawAddress, e, d)
        case (.sequentiallyConsistent, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int8(_rawAddress, e, d)
        }
        return (Bool(won), Value.decodeAtomicRepresentation(_Atomic8BitStorage(ov)))
    }

    @_transparent
    public borrowing func weakCompareExchange(
        expected: consuming Value,
        desired: consuming Value,
        ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        weakCompareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.defaultFailureOrdering)
    }

    @_transparent
    public borrowing func weakCompareExchange(
        expected: consuming Value,
        desired: consuming Value,
        successOrdering: AtomicUpdateOrdering,
        failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let e = Value.encodeAtomicRepresentation(expected)._storage
        let d = Value.encodeAtomicRepresentation(desired)._storage
        let (ov, won): (Builtin.Int8, Builtin.Int1) = switch (successOrdering, failureOrdering) {
        case (.relaxed, .relaxed): Builtin.cmpxchg_monotonic_monotonic_weak_Int8(_rawAddress, e, d)
        case (.relaxed, .acquiring): Builtin.cmpxchg_acquire_acquire_weak_Int8(_rawAddress, e, d)
        case (.relaxed, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int8(_rawAddress, e, d)
        case (.acquiring, .relaxed): Builtin.cmpxchg_acquire_monotonic_weak_Int8(_rawAddress, e, d)
        case (.acquiring, .acquiring): Builtin.cmpxchg_acquire_acquire_weak_Int8(_rawAddress, e, d)
        case (.acquiring, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int8(_rawAddress, e, d)
        case (.releasing, .relaxed): Builtin.cmpxchg_release_monotonic_weak_Int8(_rawAddress, e, d)
        case (.releasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_weak_Int8(_rawAddress, e, d)
        case (.releasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int8(_rawAddress, e, d)
        case (.acquiringAndReleasing, .relaxed): Builtin.cmpxchg_acqrel_monotonic_weak_Int8(_rawAddress, e, d)
        case (.acquiringAndReleasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_weak_Int8(_rawAddress, e, d)
        case (.acquiringAndReleasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int8(_rawAddress, e, d)
        case (.sequentiallyConsistent, .relaxed): Builtin.cmpxchg_seqcst_monotonic_weak_Int8(_rawAddress, e, d)
        case (.sequentiallyConsistent, .acquiring): Builtin.cmpxchg_seqcst_acquire_weak_Int8(_rawAddress, e, d)
        case (.sequentiallyConsistent, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int8(_rawAddress, e, d)
        }
        return (Bool(won), Value.decodeAtomicRepresentation(_Atomic8BitStorage(ov)))
    }
}

// MARK: - 16-Bit Operations

extension Atomic where Value.AtomicRepresentation == _Atomic16BitStorage {
    @_transparent
    public borrowing func load(ordering: AtomicLoadOrdering) -> Value {
        let raw: Builtin.Int16 = switch ordering {
        case .relaxed: Builtin.atomicload_monotonic_Int16(_rawAddress)
        case .acquiring: Builtin.atomicload_acquire_Int16(_rawAddress)
        case .sequentiallyConsistent: Builtin.atomicload_seqcst_Int16(_rawAddress)
        }
        return Value.decodeAtomicRepresentation(_Atomic16BitStorage(raw))
    }

    @_transparent
    public borrowing func store(_ desired: consuming Value, ordering: AtomicStoreOrdering) {
        let raw = Value.encodeAtomicRepresentation(desired)._storage
        switch ordering {
        case .relaxed: Builtin.atomicstore_monotonic_Int16(_rawAddress, raw)
        case .releasing: Builtin.atomicstore_release_Int16(_rawAddress, raw)
        case .sequentiallyConsistent: Builtin.atomicstore_seqcst_Int16(_rawAddress, raw)
        }
    }

    @_transparent
    public borrowing func exchange(_ desired: consuming Value, ordering: AtomicUpdateOrdering) -> Value {
        let raw = Value.encodeAtomicRepresentation(desired)._storage
        let old: Builtin.Int16 = switch ordering {
        case .relaxed: Builtin.atomicrmw_xchg_monotonic_Int16(_rawAddress, raw)
        case .acquiring: Builtin.atomicrmw_xchg_acquire_Int16(_rawAddress, raw)
        case .releasing: Builtin.atomicrmw_xchg_release_Int16(_rawAddress, raw)
        case .acquiringAndReleasing: Builtin.atomicrmw_xchg_acqrel_Int16(_rawAddress, raw)
        case .sequentiallyConsistent: Builtin.atomicrmw_xchg_seqcst_Int16(_rawAddress, raw)
        }
        return Value.decodeAtomicRepresentation(_Atomic16BitStorage(old))
    }

    @_transparent
    public borrowing func compareExchange(
        expected: consuming Value,
        desired: consuming Value,
        ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        compareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.defaultFailureOrdering)
    }

    @_transparent
    public borrowing func compareExchange(
        expected: consuming Value,
        desired: consuming Value,
        successOrdering: AtomicUpdateOrdering,
        failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let e = Value.encodeAtomicRepresentation(expected)._storage
        let d = Value.encodeAtomicRepresentation(desired)._storage
        let (ov, won): (Builtin.Int16, Builtin.Int1) = switch (successOrdering, failureOrdering) {
        case (.relaxed, .relaxed): Builtin.cmpxchg_monotonic_monotonic_Int16(_rawAddress, e, d)
        case (.relaxed, .acquiring): Builtin.cmpxchg_acquire_acquire_Int16(_rawAddress, e, d)
        case (.relaxed, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int16(_rawAddress, e, d)
        case (.acquiring, .relaxed): Builtin.cmpxchg_acquire_monotonic_Int16(_rawAddress, e, d)
        case (.acquiring, .acquiring): Builtin.cmpxchg_acquire_acquire_Int16(_rawAddress, e, d)
        case (.acquiring, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int16(_rawAddress, e, d)
        case (.releasing, .relaxed): Builtin.cmpxchg_release_monotonic_Int16(_rawAddress, e, d)
        case (.releasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_Int16(_rawAddress, e, d)
        case (.releasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int16(_rawAddress, e, d)
        case (.acquiringAndReleasing, .relaxed): Builtin.cmpxchg_acqrel_monotonic_Int16(_rawAddress, e, d)
        case (.acquiringAndReleasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_Int16(_rawAddress, e, d)
        case (.acquiringAndReleasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int16(_rawAddress, e, d)
        case (.sequentiallyConsistent, .relaxed): Builtin.cmpxchg_seqcst_monotonic_Int16(_rawAddress, e, d)
        case (.sequentiallyConsistent, .acquiring): Builtin.cmpxchg_seqcst_acquire_Int16(_rawAddress, e, d)
        case (.sequentiallyConsistent, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int16(_rawAddress, e, d)
        }
        return (Bool(won), Value.decodeAtomicRepresentation(_Atomic16BitStorage(ov)))
    }

    @_transparent
    public borrowing func weakCompareExchange(
        expected: consuming Value,
        desired: consuming Value,
        ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        weakCompareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.defaultFailureOrdering)
    }

    @_transparent
    public borrowing func weakCompareExchange(
        expected: consuming Value,
        desired: consuming Value,
        successOrdering: AtomicUpdateOrdering,
        failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let e = Value.encodeAtomicRepresentation(expected)._storage
        let d = Value.encodeAtomicRepresentation(desired)._storage
        let (ov, won): (Builtin.Int16, Builtin.Int1) = switch (successOrdering, failureOrdering) {
        case (.relaxed, .relaxed): Builtin.cmpxchg_monotonic_monotonic_weak_Int16(_rawAddress, e, d)
        case (.relaxed, .acquiring): Builtin.cmpxchg_acquire_acquire_weak_Int16(_rawAddress, e, d)
        case (.relaxed, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int16(_rawAddress, e, d)
        case (.acquiring, .relaxed): Builtin.cmpxchg_acquire_monotonic_weak_Int16(_rawAddress, e, d)
        case (.acquiring, .acquiring): Builtin.cmpxchg_acquire_acquire_weak_Int16(_rawAddress, e, d)
        case (.acquiring, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int16(_rawAddress, e, d)
        case (.releasing, .relaxed): Builtin.cmpxchg_release_monotonic_weak_Int16(_rawAddress, e, d)
        case (.releasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_weak_Int16(_rawAddress, e, d)
        case (.releasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int16(_rawAddress, e, d)
        case (.acquiringAndReleasing, .relaxed): Builtin.cmpxchg_acqrel_monotonic_weak_Int16(_rawAddress, e, d)
        case (.acquiringAndReleasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_weak_Int16(_rawAddress, e, d)
        case (.acquiringAndReleasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int16(_rawAddress, e, d)
        case (.sequentiallyConsistent, .relaxed): Builtin.cmpxchg_seqcst_monotonic_weak_Int16(_rawAddress, e, d)
        case (.sequentiallyConsistent, .acquiring): Builtin.cmpxchg_seqcst_acquire_weak_Int16(_rawAddress, e, d)
        case (.sequentiallyConsistent, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int16(_rawAddress, e, d)
        }
        return (Bool(won), Value.decodeAtomicRepresentation(_Atomic16BitStorage(ov)))
    }
}

// MARK: - 32-Bit Operations

extension Atomic where Value.AtomicRepresentation == _Atomic32BitStorage {
    @_transparent
    public borrowing func load(ordering: AtomicLoadOrdering) -> Value {
        let raw: Builtin.Int32 = switch ordering {
        case .relaxed: Builtin.atomicload_monotonic_Int32(_rawAddress)
        case .acquiring: Builtin.atomicload_acquire_Int32(_rawAddress)
        case .sequentiallyConsistent: Builtin.atomicload_seqcst_Int32(_rawAddress)
        }
        return Value.decodeAtomicRepresentation(_Atomic32BitStorage(raw))
    }

    @_transparent
    public borrowing func store(_ desired: consuming Value, ordering: AtomicStoreOrdering) {
        let raw = Value.encodeAtomicRepresentation(desired)._storage
        switch ordering {
        case .relaxed: Builtin.atomicstore_monotonic_Int32(_rawAddress, raw)
        case .releasing: Builtin.atomicstore_release_Int32(_rawAddress, raw)
        case .sequentiallyConsistent: Builtin.atomicstore_seqcst_Int32(_rawAddress, raw)
        }
    }

    @_transparent
    public borrowing func exchange(_ desired: consuming Value, ordering: AtomicUpdateOrdering) -> Value {
        let raw = Value.encodeAtomicRepresentation(desired)._storage
        let old: Builtin.Int32 = switch ordering {
        case .relaxed: Builtin.atomicrmw_xchg_monotonic_Int32(_rawAddress, raw)
        case .acquiring: Builtin.atomicrmw_xchg_acquire_Int32(_rawAddress, raw)
        case .releasing: Builtin.atomicrmw_xchg_release_Int32(_rawAddress, raw)
        case .acquiringAndReleasing: Builtin.atomicrmw_xchg_acqrel_Int32(_rawAddress, raw)
        case .sequentiallyConsistent: Builtin.atomicrmw_xchg_seqcst_Int32(_rawAddress, raw)
        }
        return Value.decodeAtomicRepresentation(_Atomic32BitStorage(old))
    }

    @_transparent
    public borrowing func compareExchange(
        expected: consuming Value,
        desired: consuming Value,
        ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        compareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.defaultFailureOrdering)
    }

    @_transparent
    public borrowing func compareExchange(
        expected: consuming Value,
        desired: consuming Value,
        successOrdering: AtomicUpdateOrdering,
        failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let e = Value.encodeAtomicRepresentation(expected)._storage
        let d = Value.encodeAtomicRepresentation(desired)._storage
        let (ov, won): (Builtin.Int32, Builtin.Int1) = switch (successOrdering, failureOrdering) {
        case (.relaxed, .relaxed): Builtin.cmpxchg_monotonic_monotonic_Int32(_rawAddress, e, d)
        case (.relaxed, .acquiring): Builtin.cmpxchg_acquire_acquire_Int32(_rawAddress, e, d)
        case (.relaxed, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int32(_rawAddress, e, d)
        case (.acquiring, .relaxed): Builtin.cmpxchg_acquire_monotonic_Int32(_rawAddress, e, d)
        case (.acquiring, .acquiring): Builtin.cmpxchg_acquire_acquire_Int32(_rawAddress, e, d)
        case (.acquiring, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int32(_rawAddress, e, d)
        case (.releasing, .relaxed): Builtin.cmpxchg_release_monotonic_Int32(_rawAddress, e, d)
        case (.releasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_Int32(_rawAddress, e, d)
        case (.releasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int32(_rawAddress, e, d)
        case (.acquiringAndReleasing, .relaxed): Builtin.cmpxchg_acqrel_monotonic_Int32(_rawAddress, e, d)
        case (.acquiringAndReleasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_Int32(_rawAddress, e, d)
        case (.acquiringAndReleasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int32(_rawAddress, e, d)
        case (.sequentiallyConsistent, .relaxed): Builtin.cmpxchg_seqcst_monotonic_Int32(_rawAddress, e, d)
        case (.sequentiallyConsistent, .acquiring): Builtin.cmpxchg_seqcst_acquire_Int32(_rawAddress, e, d)
        case (.sequentiallyConsistent, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int32(_rawAddress, e, d)
        }
        return (Bool(won), Value.decodeAtomicRepresentation(_Atomic32BitStorage(ov)))
    }

    @_transparent
    public borrowing func weakCompareExchange(
        expected: consuming Value,
        desired: consuming Value,
        ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        weakCompareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.defaultFailureOrdering)
    }

    @_transparent
    public borrowing func weakCompareExchange(
        expected: consuming Value,
        desired: consuming Value,
        successOrdering: AtomicUpdateOrdering,
        failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let e = Value.encodeAtomicRepresentation(expected)._storage
        let d = Value.encodeAtomicRepresentation(desired)._storage
        let (ov, won): (Builtin.Int32, Builtin.Int1) = switch (successOrdering, failureOrdering) {
        case (.relaxed, .relaxed): Builtin.cmpxchg_monotonic_monotonic_weak_Int32(_rawAddress, e, d)
        case (.relaxed, .acquiring): Builtin.cmpxchg_acquire_acquire_weak_Int32(_rawAddress, e, d)
        case (.relaxed, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int32(_rawAddress, e, d)
        case (.acquiring, .relaxed): Builtin.cmpxchg_acquire_monotonic_weak_Int32(_rawAddress, e, d)
        case (.acquiring, .acquiring): Builtin.cmpxchg_acquire_acquire_weak_Int32(_rawAddress, e, d)
        case (.acquiring, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int32(_rawAddress, e, d)
        case (.releasing, .relaxed): Builtin.cmpxchg_release_monotonic_weak_Int32(_rawAddress, e, d)
        case (.releasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_weak_Int32(_rawAddress, e, d)
        case (.releasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int32(_rawAddress, e, d)
        case (.acquiringAndReleasing, .relaxed): Builtin.cmpxchg_acqrel_monotonic_weak_Int32(_rawAddress, e, d)
        case (.acquiringAndReleasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_weak_Int32(_rawAddress, e, d)
        case (.acquiringAndReleasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int32(_rawAddress, e, d)
        case (.sequentiallyConsistent, .relaxed): Builtin.cmpxchg_seqcst_monotonic_weak_Int32(_rawAddress, e, d)
        case (.sequentiallyConsistent, .acquiring): Builtin.cmpxchg_seqcst_acquire_weak_Int32(_rawAddress, e, d)
        case (.sequentiallyConsistent, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int32(_rawAddress, e, d)
        }
        return (Bool(won), Value.decodeAtomicRepresentation(_Atomic32BitStorage(ov)))
    }
}

// MARK: - 64-Bit Operations

extension Atomic where Value.AtomicRepresentation == _Atomic64BitStorage {
    @_transparent
    public borrowing func load(ordering: AtomicLoadOrdering) -> Value {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicload_monotonic_Int64(_rawAddress)
        case .acquiring: Builtin.atomicload_acquire_Int64(_rawAddress)
        case .sequentiallyConsistent: Builtin.atomicload_seqcst_Int64(_rawAddress)
        }
        return Value.decodeAtomicRepresentation(_Atomic64BitStorage(raw))
    }

    @_transparent
    public borrowing func store(_ desired: consuming Value, ordering: AtomicStoreOrdering) {
        let raw = Value.encodeAtomicRepresentation(desired)._storage
        switch ordering {
        case .relaxed: Builtin.atomicstore_monotonic_Int64(_rawAddress, raw)
        case .releasing: Builtin.atomicstore_release_Int64(_rawAddress, raw)
        case .sequentiallyConsistent: Builtin.atomicstore_seqcst_Int64(_rawAddress, raw)
        }
    }

    @_transparent
    public borrowing func exchange(_ desired: consuming Value, ordering: AtomicUpdateOrdering) -> Value {
        let raw = Value.encodeAtomicRepresentation(desired)._storage
        let old: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_xchg_monotonic_Int64(_rawAddress, raw)
        case .acquiring: Builtin.atomicrmw_xchg_acquire_Int64(_rawAddress, raw)
        case .releasing: Builtin.atomicrmw_xchg_release_Int64(_rawAddress, raw)
        case .acquiringAndReleasing: Builtin.atomicrmw_xchg_acqrel_Int64(_rawAddress, raw)
        case .sequentiallyConsistent: Builtin.atomicrmw_xchg_seqcst_Int64(_rawAddress, raw)
        }
        return Value.decodeAtomicRepresentation(_Atomic64BitStorage(old))
    }

    @_transparent
    public borrowing func compareExchange(
        expected: consuming Value,
        desired: consuming Value,
        ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        compareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.defaultFailureOrdering)
    }

    @_transparent
    public borrowing func compareExchange(
        expected: consuming Value,
        desired: consuming Value,
        successOrdering: AtomicUpdateOrdering,
        failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let e = Value.encodeAtomicRepresentation(expected)._storage
        let d = Value.encodeAtomicRepresentation(desired)._storage
        let (ov, won): (Builtin.Int64, Builtin.Int1) = switch (successOrdering, failureOrdering) {
        case (.relaxed, .relaxed): Builtin.cmpxchg_monotonic_monotonic_Int64(_rawAddress, e, d)
        case (.relaxed, .acquiring): Builtin.cmpxchg_acquire_acquire_Int64(_rawAddress, e, d)
        case (.relaxed, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int64(_rawAddress, e, d)
        case (.acquiring, .relaxed): Builtin.cmpxchg_acquire_monotonic_Int64(_rawAddress, e, d)
        case (.acquiring, .acquiring): Builtin.cmpxchg_acquire_acquire_Int64(_rawAddress, e, d)
        case (.acquiring, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int64(_rawAddress, e, d)
        case (.releasing, .relaxed): Builtin.cmpxchg_release_monotonic_Int64(_rawAddress, e, d)
        case (.releasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_Int64(_rawAddress, e, d)
        case (.releasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int64(_rawAddress, e, d)
        case (.acquiringAndReleasing, .relaxed): Builtin.cmpxchg_acqrel_monotonic_Int64(_rawAddress, e, d)
        case (.acquiringAndReleasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_Int64(_rawAddress, e, d)
        case (.acquiringAndReleasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int64(_rawAddress, e, d)
        case (.sequentiallyConsistent, .relaxed): Builtin.cmpxchg_seqcst_monotonic_Int64(_rawAddress, e, d)
        case (.sequentiallyConsistent, .acquiring): Builtin.cmpxchg_seqcst_acquire_Int64(_rawAddress, e, d)
        case (.sequentiallyConsistent, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int64(_rawAddress, e, d)
        }
        return (Bool(won), Value.decodeAtomicRepresentation(_Atomic64BitStorage(ov)))
    }

    @_transparent
    public borrowing func weakCompareExchange(
        expected: consuming Value,
        desired: consuming Value,
        ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        weakCompareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.defaultFailureOrdering)
    }

    @_transparent
    public borrowing func weakCompareExchange(
        expected: consuming Value,
        desired: consuming Value,
        successOrdering: AtomicUpdateOrdering,
        failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let e = Value.encodeAtomicRepresentation(expected)._storage
        let d = Value.encodeAtomicRepresentation(desired)._storage
        let (ov, won): (Builtin.Int64, Builtin.Int1) = switch (successOrdering, failureOrdering) {
        case (.relaxed, .relaxed): Builtin.cmpxchg_monotonic_monotonic_weak_Int64(_rawAddress, e, d)
        case (.relaxed, .acquiring): Builtin.cmpxchg_acquire_acquire_weak_Int64(_rawAddress, e, d)
        case (.relaxed, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int64(_rawAddress, e, d)
        case (.acquiring, .relaxed): Builtin.cmpxchg_acquire_monotonic_weak_Int64(_rawAddress, e, d)
        case (.acquiring, .acquiring): Builtin.cmpxchg_acquire_acquire_weak_Int64(_rawAddress, e, d)
        case (.acquiring, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int64(_rawAddress, e, d)
        case (.releasing, .relaxed): Builtin.cmpxchg_release_monotonic_weak_Int64(_rawAddress, e, d)
        case (.releasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_weak_Int64(_rawAddress, e, d)
        case (.releasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int64(_rawAddress, e, d)
        case (.acquiringAndReleasing, .relaxed): Builtin.cmpxchg_acqrel_monotonic_weak_Int64(_rawAddress, e, d)
        case (.acquiringAndReleasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_weak_Int64(_rawAddress, e, d)
        case (.acquiringAndReleasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int64(_rawAddress, e, d)
        case (.sequentiallyConsistent, .relaxed): Builtin.cmpxchg_seqcst_monotonic_weak_Int64(_rawAddress, e, d)
        case (.sequentiallyConsistent, .acquiring): Builtin.cmpxchg_seqcst_acquire_weak_Int64(_rawAddress, e, d)
        case (.sequentiallyConsistent, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int64(_rawAddress, e, d)
        }
        return (Bool(won), Value.decodeAtomicRepresentation(_Atomic64BitStorage(ov)))
    }
}

// MARK: - 128-Bit Operations (ARMv8.4 LSE2 LDP/STP & ARMv8.1 CASPAL)

extension Atomic where Value.AtomicRepresentation == _Atomic128BitStorage {
    @_transparent
    public borrowing func load(ordering: AtomicLoadOrdering) -> Value {
        let raw: Builtin.Int128 = switch ordering {
        case .relaxed: Builtin.atomicload_monotonic_Int128(_rawAddress)
        case .acquiring: Builtin.atomicload_acquire_Int128(_rawAddress)
        case .sequentiallyConsistent: Builtin.atomicload_seqcst_Int128(_rawAddress)
        }
        return Value.decodeAtomicRepresentation(_Atomic128BitStorage(raw))
    }

    @_transparent
    public borrowing func store(_ desired: consuming Value, ordering: AtomicStoreOrdering) {
        let raw = Value.encodeAtomicRepresentation(desired)._storage
        switch ordering {
        case .relaxed: Builtin.atomicstore_monotonic_Int128(_rawAddress, raw)
        case .releasing: Builtin.atomicstore_release_Int128(_rawAddress, raw)
        case .sequentiallyConsistent: Builtin.atomicstore_seqcst_Int128(_rawAddress, raw)
        }
    }

    @_transparent
    public borrowing func exchange(_ desired: consuming Value, ordering: AtomicUpdateOrdering) -> Value {
        let raw = Value.encodeAtomicRepresentation(desired)._storage
        let old: Builtin.Int128 = switch ordering {
        case .relaxed: Builtin.atomicrmw_xchg_monotonic_Int128(_rawAddress, raw)
        case .acquiring: Builtin.atomicrmw_xchg_acquire_Int128(_rawAddress, raw)
        case .releasing: Builtin.atomicrmw_xchg_release_Int128(_rawAddress, raw)
        case .acquiringAndReleasing: Builtin.atomicrmw_xchg_acqrel_Int128(_rawAddress, raw)
        case .sequentiallyConsistent: Builtin.atomicrmw_xchg_seqcst_Int128(_rawAddress, raw)
        }
        return Value.decodeAtomicRepresentation(_Atomic128BitStorage(old))
    }

    @_transparent
    public borrowing func compareExchange(
        expected: consuming Value,
        desired: consuming Value,
        ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        compareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.defaultFailureOrdering)
    }

    @_transparent
    public borrowing func compareExchange(
        expected: consuming Value,
        desired: consuming Value,
        successOrdering: AtomicUpdateOrdering,
        failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let e = Value.encodeAtomicRepresentation(expected)._storage
        let d = Value.encodeAtomicRepresentation(desired)._storage
        let (ov, won): (Builtin.Int128, Builtin.Int1) = switch (successOrdering, failureOrdering) {
        case (.relaxed, .relaxed): Builtin.cmpxchg_monotonic_monotonic_Int128(_rawAddress, e, d)
        case (.relaxed, .acquiring): Builtin.cmpxchg_acquire_acquire_Int128(_rawAddress, e, d)
        case (.relaxed, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int128(_rawAddress, e, d)
        case (.acquiring, .relaxed): Builtin.cmpxchg_acquire_monotonic_Int128(_rawAddress, e, d)
        case (.acquiring, .acquiring): Builtin.cmpxchg_acquire_acquire_Int128(_rawAddress, e, d)
        case (.acquiring, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int128(_rawAddress, e, d)
        case (.releasing, .relaxed): Builtin.cmpxchg_release_monotonic_Int128(_rawAddress, e, d)
        case (.releasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_Int128(_rawAddress, e, d)
        case (.releasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int128(_rawAddress, e, d)
        case (.acquiringAndReleasing, .relaxed): Builtin.cmpxchg_acqrel_monotonic_Int128(_rawAddress, e, d)
        case (.acquiringAndReleasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_Int128(_rawAddress, e, d)
        case (.acquiringAndReleasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int128(_rawAddress, e, d)
        case (.sequentiallyConsistent, .relaxed): Builtin.cmpxchg_seqcst_monotonic_Int128(_rawAddress, e, d)
        case (.sequentiallyConsistent, .acquiring): Builtin.cmpxchg_seqcst_acquire_Int128(_rawAddress, e, d)
        case (.sequentiallyConsistent, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_Int128(_rawAddress, e, d)
        }
        return (Bool(won), Value.decodeAtomicRepresentation(_Atomic128BitStorage(ov)))
    }

    @_transparent
    public borrowing func weakCompareExchange(
        expected: consuming Value,
        desired: consuming Value,
        ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        weakCompareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.defaultFailureOrdering)
    }

    @_transparent
    public borrowing func weakCompareExchange(
        expected: consuming Value,
        desired: consuming Value,
        successOrdering: AtomicUpdateOrdering,
        failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let e = Value.encodeAtomicRepresentation(expected)._storage
        let d = Value.encodeAtomicRepresentation(desired)._storage
        let (ov, won): (Builtin.Int128, Builtin.Int1) = switch (successOrdering, failureOrdering) {
        case (.relaxed, .relaxed): Builtin.cmpxchg_monotonic_monotonic_weak_Int128(_rawAddress, e, d)
        case (.relaxed, .acquiring): Builtin.cmpxchg_acquire_acquire_weak_Int128(_rawAddress, e, d)
        case (.relaxed, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int128(_rawAddress, e, d)
        case (.acquiring, .relaxed): Builtin.cmpxchg_acquire_monotonic_weak_Int128(_rawAddress, e, d)
        case (.acquiring, .acquiring): Builtin.cmpxchg_acquire_acquire_weak_Int128(_rawAddress, e, d)
        case (.acquiring, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int128(_rawAddress, e, d)
        case (.releasing, .relaxed): Builtin.cmpxchg_release_monotonic_weak_Int128(_rawAddress, e, d)
        case (.releasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_weak_Int128(_rawAddress, e, d)
        case (.releasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int128(_rawAddress, e, d)
        case (.acquiringAndReleasing, .relaxed): Builtin.cmpxchg_acqrel_monotonic_weak_Int128(_rawAddress, e, d)
        case (.acquiringAndReleasing, .acquiring): Builtin.cmpxchg_acqrel_acquire_weak_Int128(_rawAddress, e, d)
        case (.acquiringAndReleasing, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int128(_rawAddress, e, d)
        case (.sequentiallyConsistent, .relaxed): Builtin.cmpxchg_seqcst_monotonic_weak_Int128(_rawAddress, e, d)
        case (.sequentiallyConsistent, .acquiring): Builtin.cmpxchg_seqcst_acquire_weak_Int128(_rawAddress, e, d)
        case (.sequentiallyConsistent, .sequentiallyConsistent): Builtin.cmpxchg_seqcst_seqcst_weak_Int128(_rawAddress, e, d)
        }
        return (Bool(won), Value.decodeAtomicRepresentation(_Atomic128BitStorage(ov)))
    }
}

// MARK: - WordPair (128-bit Double-Wide Atomic)

/// A pair of two machine words (`UInt`, `UInt`) supporting single-instruction 128-bit
/// ARMv8.1 `caspal` and ARMv8.4 LSE2 atomic `ldp`/`stp` on 64-bit Apple Silicon.
@frozen
public struct WordPair: Sendable, Hashable, Comparable {
    public var first: UInt
    public var second: UInt

    @_transparent
    public init(first: UInt, second: UInt) {
        self.first = first
        self.second = second
    }

    @_transparent
    public static func < (lhs: WordPair, rhs: WordPair) -> Bool {
        lhs.first != rhs.first ? lhs.first < rhs.first : lhs.second < rhs.second
    }
}

extension WordPair: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic128BitStorage

    @_transparent
    public static func encodeAtomicRepresentation(_ value: consuming WordPair) -> _Atomic128BitStorage {
        let lo = Builtin.zext_Int64_Int128(value.first._value)
        let hi = Builtin.shl_Int128(Builtin.zext_Int64_Int128(value.second._value), Builtin.zext_Int64_Int128(UInt64(64)._value))
        return _Atomic128BitStorage(Builtin.or_Int128(lo, hi))
    }

    @_transparent
    public static func decodeAtomicRepresentation(_ representation: consuming _Atomic128BitStorage) -> WordPair {
        let lo = Builtin.trunc_Int128_Int64(representation._storage)
        let hi = Builtin.trunc_Int128_Int64(Builtin.lshr_Int128(representation._storage, Builtin.zext_Int64_Int128(UInt64(64)._value)))
        return WordPair(first: UInt(lo), second: UInt(hi))
    }
}

// MARK: - Standard Conformances (Bool, Integers, Floats)

extension Bool: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic8BitStorage

    @_transparent
    public static func encodeAtomicRepresentation(_ value: consuming Bool) -> _Atomic8BitStorage {
        _Atomic8BitStorage(Builtin.zext_Int1_Int8(value._value))
    }

    @_transparent
    public static func decodeAtomicRepresentation(_ representation: consuming _Atomic8BitStorage) -> Bool {
        UInt8(representation._storage) != 0
    }
}

extension Atomic where Value == Bool {
    @discardableResult @_transparent
    public borrowing func logicalOr(_ operand: Bool, ordering: AtomicUpdateOrdering) -> (oldValue: Bool, newValue: Bool) {
        let v = UInt8(operand ? 1 : 0)._value
        let raw: Builtin.Int8 = switch ordering {
        case .relaxed: Builtin.atomicrmw_or_monotonic_Int8(_rawAddress, v)
        case .acquiring: Builtin.atomicrmw_or_acquire_Int8(_rawAddress, v)
        case .releasing: Builtin.atomicrmw_or_release_Int8(_rawAddress, v)
        case .acquiringAndReleasing: Builtin.atomicrmw_or_acqrel_Int8(_rawAddress, v)
        case .sequentiallyConsistent: Builtin.atomicrmw_or_seqcst_Int8(_rawAddress, v)
        }
        let old = UInt8(raw) != 0
        return (old, old || operand)
    }

    @discardableResult @_transparent
    public borrowing func logicalAnd(_ operand: Bool, ordering: AtomicUpdateOrdering) -> (oldValue: Bool, newValue: Bool) {
        let v = UInt8(operand ? 1 : 0)._value
        let raw: Builtin.Int8 = switch ordering {
        case .relaxed: Builtin.atomicrmw_and_monotonic_Int8(_rawAddress, v)
        case .acquiring: Builtin.atomicrmw_and_acquire_Int8(_rawAddress, v)
        case .releasing: Builtin.atomicrmw_and_release_Int8(_rawAddress, v)
        case .acquiringAndReleasing: Builtin.atomicrmw_and_acqrel_Int8(_rawAddress, v)
        case .sequentiallyConsistent: Builtin.atomicrmw_and_seqcst_Int8(_rawAddress, v)
        }
        let old = UInt8(raw) != 0
        return (old, old && operand)
    }

    @discardableResult @_transparent
    public borrowing func logicalXor(_ operand: Bool, ordering: AtomicUpdateOrdering) -> (oldValue: Bool, newValue: Bool) {
        let v = UInt8(operand ? 1 : 0)._value
        let raw: Builtin.Int8 = switch ordering {
        case .relaxed: Builtin.atomicrmw_xor_monotonic_Int8(_rawAddress, v)
        case .acquiring: Builtin.atomicrmw_xor_acquire_Int8(_rawAddress, v)
        case .releasing: Builtin.atomicrmw_xor_release_Int8(_rawAddress, v)
        case .acquiringAndReleasing: Builtin.atomicrmw_xor_acqrel_Int8(_rawAddress, v)
        case .sequentiallyConsistent: Builtin.atomicrmw_xor_seqcst_Int8(_rawAddress, v)
        }
        let old = UInt8(raw) != 0
        return (old, old != operand)
    }
}

extension Int8: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic8BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Int8) -> _Atomic8BitStorage { _Atomic8BitStorage(value._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic8BitStorage) -> Int8 { Int8(r._storage) }
}
extension UInt8: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic8BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UInt8) -> _Atomic8BitStorage { _Atomic8BitStorage(value._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic8BitStorage) -> UInt8 { UInt8(r._storage) }
}
extension Int16: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic16BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Int16) -> _Atomic16BitStorage { _Atomic16BitStorage(value._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic16BitStorage) -> Int16 { Int16(r._storage) }
}
extension UInt16: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic16BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UInt16) -> _Atomic16BitStorage { _Atomic16BitStorage(value._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic16BitStorage) -> UInt16 { UInt16(r._storage) }
}
extension Int32: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic32BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Int32) -> _Atomic32BitStorage { _Atomic32BitStorage(value._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic32BitStorage) -> Int32 { Int32(r._storage) }
}
extension UInt32: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic32BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UInt32) -> _Atomic32BitStorage { _Atomic32BitStorage(value._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic32BitStorage) -> UInt32 { UInt32(r._storage) }
}
extension Int64: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic64BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Int64) -> _Atomic64BitStorage { _Atomic64BitStorage(value._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic64BitStorage) -> Int64 { Int64(r._storage) }
}
extension UInt64: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic64BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UInt64) -> _Atomic64BitStorage { _Atomic64BitStorage(value._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic64BitStorage) -> UInt64 { UInt64(r._storage) }
}
extension Int: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic64BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Int) -> _Atomic64BitStorage { _Atomic64BitStorage(value._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic64BitStorage) -> Int { Int(r._storage) }
}
extension UInt: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic64BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UInt) -> _Atomic64BitStorage { _Atomic64BitStorage(value._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic64BitStorage) -> UInt { UInt(r._storage) }
}
extension Float: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic32BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Float) -> _Atomic32BitStorage { _Atomic32BitStorage(value.bitPattern._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic32BitStorage) -> Float { Float(bitPattern: UInt32(r._storage)) }
}
extension Double: AtomicRepresentable {
    public typealias AtomicRepresentation = _Atomic64BitStorage
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Double) -> _Atomic64BitStorage { _Atomic64BitStorage(value.bitPattern._value) }
    @_transparent public static func decodeAtomicRepresentation(_ r: consuming _Atomic64BitStorage) -> Double { Double(bitPattern: UInt64(r._storage)) }
}

// MARK: - Single-Instruction ARMv8.1 LSE Integer RMW (Int, UInt, UInt32, Int32, UInt64, Int64)

extension Atomic where Value == Int {
    @discardableResult @_transparent
    public borrowing func wrappingAdd(_ operand: Int, ordering: AtomicUpdateOrdering) -> (oldValue: Int, newValue: Int) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_add_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_add_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_add_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_add_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_add_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = Int(raw)
        return (old, old &+ operand)
    }

    @discardableResult @_transparent
    public borrowing func wrappingSubtract(_ operand: Int, ordering: AtomicUpdateOrdering) -> (oldValue: Int, newValue: Int) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_sub_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_sub_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_sub_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_sub_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_sub_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = Int(raw)
        return (old, old &- operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseOr(_ operand: Int, ordering: AtomicUpdateOrdering) -> (oldValue: Int, newValue: Int) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_or_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_or_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_or_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_or_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_or_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = Int(raw)
        return (old, old | operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseAnd(_ operand: Int, ordering: AtomicUpdateOrdering) -> (oldValue: Int, newValue: Int) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_and_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_and_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_and_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_and_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_and_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = Int(raw)
        return (old, old & operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseXor(_ operand: Int, ordering: AtomicUpdateOrdering) -> (oldValue: Int, newValue: Int) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_xor_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_xor_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_xor_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_xor_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_xor_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = Int(raw)
        return (old, old ^ operand)
    }

    @discardableResult @_transparent
    public borrowing func min(_ operand: Int, ordering: AtomicUpdateOrdering) -> (oldValue: Int, newValue: Int) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_min_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_min_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_min_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_min_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_min_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = Int(raw)
        return (old, Swift.min(old, operand))
    }

    @discardableResult @_transparent
    public borrowing func max(_ operand: Int, ordering: AtomicUpdateOrdering) -> (oldValue: Int, newValue: Int) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_max_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_max_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_max_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_max_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_max_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = Int(raw)
        return (old, Swift.max(old, operand))
    }

    /// Overflow-checked addition (compiles to a CAS loop; prefer ``wrappingAdd(_:ordering:)`` on hot paths).
    @discardableResult @_transparent
    public borrowing func add(_ operand: Int, ordering: AtomicUpdateOrdering) -> (oldValue: Int, newValue: Int) {
        var cur = load(ordering: .relaxed)
        while true {
            let next = cur + operand
            let r = weakCompareExchange(expected: cur, desired: next, ordering: ordering)
            if r.exchanged { return (cur, next) }
            cur = r.original
        }
    }

    /// Overflow-checked subtraction (compiles to a CAS loop; prefer ``wrappingSubtract(_:ordering:)`` on hot paths).
    @discardableResult @_transparent
    public borrowing func subtract(_ operand: Int, ordering: AtomicUpdateOrdering) -> (oldValue: Int, newValue: Int) {
        var cur = load(ordering: .relaxed)
        while true {
            let next = cur - operand
            let r = weakCompareExchange(expected: cur, desired: next, ordering: ordering)
            if r.exchanged { return (cur, next) }
            cur = r.original
        }
    }
}

extension Atomic where Value == UInt {
    @discardableResult @_transparent
    public borrowing func wrappingAdd(_ operand: UInt, ordering: AtomicUpdateOrdering) -> (oldValue: UInt, newValue: UInt) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_add_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_add_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_add_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_add_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_add_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = UInt(raw)
        return (old, old &+ operand)
    }

    @discardableResult @_transparent
    public borrowing func wrappingSubtract(_ operand: UInt, ordering: AtomicUpdateOrdering) -> (oldValue: UInt, newValue: UInt) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_sub_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_sub_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_sub_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_sub_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_sub_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = UInt(raw)
        return (old, old &- operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseOr(_ operand: UInt, ordering: AtomicUpdateOrdering) -> (oldValue: UInt, newValue: UInt) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_or_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_or_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_or_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_or_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_or_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = UInt(raw)
        return (old, old | operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseAnd(_ operand: UInt, ordering: AtomicUpdateOrdering) -> (oldValue: UInt, newValue: UInt) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_and_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_and_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_and_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_and_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_and_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = UInt(raw)
        return (old, old & operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseXor(_ operand: UInt, ordering: AtomicUpdateOrdering) -> (oldValue: UInt, newValue: UInt) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_xor_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_xor_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_xor_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_xor_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_xor_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = UInt(raw)
        return (old, old ^ operand)
    }
}

extension Atomic where Value == UInt32 {
    @discardableResult @_transparent
    public borrowing func wrappingAdd(_ operand: UInt32, ordering: AtomicUpdateOrdering) -> (oldValue: UInt32, newValue: UInt32) {
        let raw: Builtin.Int32 = switch ordering {
        case .relaxed: Builtin.atomicrmw_add_monotonic_Int32(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_add_acquire_Int32(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_add_release_Int32(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_add_acqrel_Int32(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_add_seqcst_Int32(_rawAddress, operand._value)
        }
        let old = UInt32(raw)
        return (old, old &+ operand)
    }

    @discardableResult @_transparent
    public borrowing func wrappingSubtract(_ operand: UInt32, ordering: AtomicUpdateOrdering) -> (oldValue: UInt32, newValue: UInt32) {
        let raw: Builtin.Int32 = switch ordering {
        case .relaxed: Builtin.atomicrmw_sub_monotonic_Int32(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_sub_acquire_Int32(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_sub_release_Int32(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_sub_acqrel_Int32(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_sub_seqcst_Int32(_rawAddress, operand._value)
        }
        let old = UInt32(raw)
        return (old, old &- operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseOr(_ operand: UInt32, ordering: AtomicUpdateOrdering) -> (oldValue: UInt32, newValue: UInt32) {
        let raw: Builtin.Int32 = switch ordering {
        case .relaxed: Builtin.atomicrmw_or_monotonic_Int32(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_or_acquire_Int32(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_or_release_Int32(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_or_acqrel_Int32(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_or_seqcst_Int32(_rawAddress, operand._value)
        }
        let old = UInt32(raw)
        return (old, old | operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseAnd(_ operand: UInt32, ordering: AtomicUpdateOrdering) -> (oldValue: UInt32, newValue: UInt32) {
        let raw: Builtin.Int32 = switch ordering {
        case .relaxed: Builtin.atomicrmw_and_monotonic_Int32(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_and_acquire_Int32(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_and_release_Int32(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_and_acqrel_Int32(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_and_seqcst_Int32(_rawAddress, operand._value)
        }
        let old = UInt32(raw)
        return (old, old & operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseXor(_ operand: UInt32, ordering: AtomicUpdateOrdering) -> (oldValue: UInt32, newValue: UInt32) {
        let raw: Builtin.Int32 = switch ordering {
        case .relaxed: Builtin.atomicrmw_xor_monotonic_Int32(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_xor_acquire_Int32(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_xor_release_Int32(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_xor_acqrel_Int32(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_xor_seqcst_Int32(_rawAddress, operand._value)
        }
        let old = UInt32(raw)
        return (old, old ^ operand)
    }

    /// Blocks in the kernel (`os_sync_wait_on_address`) while this atomic equals `expected`.
    ///
    /// Returns `true` if woken or if the value already differed; returns `false` only on timeout (`ETIMEDOUT`).
    @discardableResult
    public borrowing func wait(whileEqualTo expected: UInt32, timeoutNanoseconds: UInt64 = .max) -> Bool {
        let rc = unsafe csync_wait32(UnsafeMutablePointer<UInt32>(_rawAddress), expected, timeoutNanoseconds)
        // ETIMEDOUT == 60 on Darwin
        return rc != 60
    }

    /// Wakes one thread parked in ``wait(whileEqualTo:timeoutNanoseconds:)`` on this atomic.
    public borrowing func wakeOne() {
        unsafe csync_wake32_one(UnsafeMutablePointer<UInt32>(_rawAddress))
    }

    /// Wakes all threads parked in ``wait(whileEqualTo:timeoutNanoseconds:)`` on this atomic.
    public borrowing func wakeAll() {
        unsafe csync_wake32_all(UnsafeMutablePointer<UInt32>(_rawAddress))
    }
}

extension Atomic where Value == UInt64 {
    @discardableResult @_transparent
    public borrowing func wrappingAdd(_ operand: UInt64, ordering: AtomicUpdateOrdering) -> (oldValue: UInt64, newValue: UInt64) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_add_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_add_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_add_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_add_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_add_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = UInt64(raw)
        return (old, old &+ operand)
    }

    @discardableResult @_transparent
    public borrowing func wrappingSubtract(_ operand: UInt64, ordering: AtomicUpdateOrdering) -> (oldValue: UInt64, newValue: UInt64) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_sub_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_sub_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_sub_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_sub_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_sub_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = UInt64(raw)
        return (old, old &- operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseOr(_ operand: UInt64, ordering: AtomicUpdateOrdering) -> (oldValue: UInt64, newValue: UInt64) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_or_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_or_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_or_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_or_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_or_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = UInt64(raw)
        return (old, old | operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseAnd(_ operand: UInt64, ordering: AtomicUpdateOrdering) -> (oldValue: UInt64, newValue: UInt64) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_and_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_and_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_and_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_and_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_and_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = UInt64(raw)
        return (old, old & operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseXor(_ operand: UInt64, ordering: AtomicUpdateOrdering) -> (oldValue: UInt64, newValue: UInt64) {
        let raw: Builtin.Int64 = switch ordering {
        case .relaxed: Builtin.atomicrmw_xor_monotonic_Int64(_rawAddress, operand._value)
        case .acquiring: Builtin.atomicrmw_xor_acquire_Int64(_rawAddress, operand._value)
        case .releasing: Builtin.atomicrmw_xor_release_Int64(_rawAddress, operand._value)
        case .acquiringAndReleasing: Builtin.atomicrmw_xor_acqrel_Int64(_rawAddress, operand._value)
        case .sequentiallyConsistent: Builtin.atomicrmw_xor_seqcst_Int64(_rawAddress, operand._value)
        }
        let old = UInt64(raw)
        return (old, old ^ operand)
    }

    /// Blocks in the kernel (`os_sync_wait_on_address`) while this 64-bit atomic equals `expected`.
    @discardableResult
    public borrowing func wait(whileEqualTo expected: UInt64, timeoutNanoseconds: UInt64 = .max) -> Bool {
        let rc = unsafe csync_wait64(UnsafeMutablePointer<UInt64>(_rawAddress), expected, timeoutNanoseconds)
        return rc != 60
    }

    /// Wakes one thread parked in ``wait(whileEqualTo:timeoutNanoseconds:)`` on this atomic.
    public borrowing func wakeOne() {
        unsafe csync_wake64_one(UnsafeMutablePointer<UInt64>(_rawAddress))
    }

    /// Wakes all threads parked in ``wait(whileEqualTo:timeoutNanoseconds:)`` on this atomic.
    public borrowing func wakeAll() {
        unsafe csync_wake64_all(UnsafeMutablePointer<UInt64>(_rawAddress))
    }
}

// MARK: - AtomicLazyReference<Instance>

/// A lock-free, write-once lazy atomic reference supporting single-instruction `ldapr` reads.
@frozen
@_staticExclusiveOnly
public struct AtomicLazyReference<Instance: AnyObject>: ~Copyable {
    @usableFromInline
    internal let _storage = Atomic<UInt>(0)

    @_transparent
    public init() {}

    deinit {
        let bits = _storage.load(ordering: .acquiring)
        if bits != 0, let ptr = unsafe UnsafeRawPointer(bitPattern: bits) {
            unsafe Unmanaged<Instance>.fromOpaque(ptr).release()
        }
    }

    /// Loads the stored reference if initialized, or `nil` otherwise.
    @_transparent
    public borrowing func load() -> Instance? {
        let bits = _storage.load(ordering: .acquiring)
        guard bits != 0, let ptr = unsafe UnsafeRawPointer(bitPattern: bits) else { return nil }
        return unsafe Unmanaged<Instance>.fromOpaque(ptr).takeUnretainedValue()
    }

    /// Atomically installs `desired` if still `nil`, returning the winning reference.
    @_transparent
    public borrowing func storeIfNil(_ desired: consuming Instance) -> Instance {
        let unmanaged = unsafe Unmanaged.passRetained(desired)
        let bits = UInt(bitPattern: unsafe unmanaged.toOpaque())
        let (exchanged, original) = _storage.compareExchange(
            expected: 0,
            desired: bits,
            successOrdering: .acquiringAndReleasing,
            failureOrdering: .acquiring
        )
        if exchanged {
            return unsafe unmanaged.takeUnretainedValue()
        }
        unsafe unmanaged.release()
        let winnerPtr = unsafe UnsafeRawPointer(bitPattern: original)!
        return unsafe Unmanaged<Instance>.fromOpaque(winnerPtr).takeUnretainedValue()
    }
}

extension AtomicLazyReference: @unchecked Sendable where Instance: Sendable {}
