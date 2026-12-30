// Sync/Cell.swift
// Low-level inline storage cell, Apple Silicon 128-byte cache-line isolation,
// and SE-0414 disconnected-region ownership carrier.

public import Builtin

/// Raw inline storage for an address-pinned `~Copyable` value.
@frozen
@_rawLayout(like: Value, movesAsLike)
@usableFromInline
internal struct _SyncCell<Value: ~Copyable>: ~Copyable {
    @usableFromInline
    @_transparent
    internal var _rawAddress: Builtin.RawPointer {
        Builtin.addressOfRawLayout(self)
    }

    @usableFromInline
    @_transparent
    internal var _address: UnsafeMutablePointer<Value> {
        unsafe UnsafeMutablePointer<Value>(_rawAddress)
    }

    @usableFromInline
    @_transparent
    internal init(_ initialValue: consuming Value) {
        unsafe _address.initialize(to: initialValue)
    }

    @usableFromInline
    deinit {
        unsafe _address.deinitialize(count: 1)
    }
}

/// Raw uninitialized inline storage for a `~Copyable` value (used by ``OnceCell``).
@frozen
@_rawLayout(like: Value, movesAsLike)
@usableFromInline
internal struct _UninitializedSyncCell<Value: ~Copyable>: ~Copyable {
    @usableFromInline
    @_transparent
    internal var _rawAddress: Builtin.RawPointer {
        Builtin.addressOfRawLayout(self)
    }

    @usableFromInline
    @_transparent
    internal var _address: UnsafeMutablePointer<Value> {
        unsafe UnsafeMutablePointer<Value>(_rawAddress)
    }

    @usableFromInline
    @_transparent
    internal init() {}
}

// MARK: - 128-Byte Apple Silicon Cache-Line Isolation

/// Wraps a value with 128 bytes of leading inline padding to prevent false sharing
/// on Apple Silicon L1/L2 cache lines (M1–M5 / A14–A19).
///
/// Place hot atomics, locks, or per-worker state inside `CacheAligned` so independent
/// cores never invalidate each other's cache lines:
///
/// ```swift
/// let counters = InlineArray<64, CacheAligned<Atomic<Int>>> { _ in
///     CacheAligned(Atomic(0))
/// }
/// ```
@frozen
public struct CacheAligned<Value: ~Copyable>: ~Copyable {
    // 128 bytes of inline leading padding guarantees `value` sits on a distinct
    // Apple Silicon 128-byte cache line from any preceding field or adjacent element.
    @usableFromInline
    internal let _pad = InlineArray<16, UInt64>(repeating: 0)

    /// The cache-line-isolated value.
    public var value: Value

    /// Creates a cache-line-isolated wrapper around `value`.
    @_transparent
    public init(_ value: consuming Value) {
        self.value = value
    }
}

extension CacheAligned: Sendable where Value: Sendable & ~Copyable {}

// MARK: - SE-0414 Disconnected Isolation Region Carrier

/// Holds a `~Copyable` value known to live in a disconnected isolation region,
/// allowing non-`Sendable` values to be stored in generic containers and transferred
/// safely across concurrency boundaries.
@frozen
@safe
public struct Disconnected<Value: ~Copyable>: ~Copyable, Sendable {
    @usableFromInline
    internal nonisolated(unsafe) var _value: Value

    /// Wraps a freshly disconnected value.
    @_transparent
    public init(_ value: consuming sending Value) {
        unsafe self._value = value
    }

    /// Consumes the carrier and returns the wrapped value in a disconnected region.
    @_transparent
    public consuming func consume() -> sending Value {
        let value = unsafe consume _value
        return value
    }

    /// Exchanges the held value with `newValue` and returns the previous value.
    @_transparent
    @discardableResult
    public mutating func exchange(newValue: consuming sending Value) -> sending Value {
        let old = unsafe consume _value
        self = Disconnected(newValue)
        return old
    }

    /// Borrows the wrapped value in place while preserving its disconnected-region invariant.
    @_transparent
    public mutating func withValue<Return: ~Copyable, Failure: Error>(
        _ body: (inout sending Value) throws(Failure) -> sending Return
    ) throws(Failure) -> sending Return {
        var value = unsafe consume _value
        do throws(Failure) {
            let result = try body(&value)
            self = Disconnected(value)
            return result
        } catch {
            self = Disconnected(value)
            throw error
        }
    }
}
