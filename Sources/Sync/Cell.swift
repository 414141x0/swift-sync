// Memory that stays in one place, on lines of its own, or on its way to another thread.

import Builtin

/// Memory in place that can be changed although it is a constant. Whoever uses it sees to it that only one does.
///
/// Take `address` first and then change what is there. With both in one expression the thread sanitizer thinks that all around the cell changes as well.
@frozen @_rawLayout(like: Value, movesAsLike) @usableFromInline
struct Cell<Value: ~Copyable>: ~Copyable {
    @_transparent @usableFromInline var address: UnsafeMutablePointer<Value> {
        unsafe UnsafeMutablePointer(Builtin.addressOfRawLayout(self))
    }
    @_transparent @usableFromInline init(_ value: consuming Value) { unsafe address.initialize(to: value) }
    @inlinable deinit { unsafe address.deinitialize(count: 1) }
}

/// The same with nothing in it yet. Whoever fills it also has to empty it.
///
/// It doesn't say `movesAsLike`: with that, the compiler takes for granted that there always is a value.
@frozen @_rawLayout(like: Value) @usableFromInline
struct EmptyCell<Value: ~Copyable>: ~Copyable {
    @_transparent @usableFromInline var address: UnsafeMutablePointer<Value> {
        unsafe UnsafeMutablePointer(Builtin.addressOfRawLayout(self))
    }
    @_transparent @usableFromInline init() {}
}

/// Keeps a value on lines of memory of its own, so that threads that change what lies beside it don't slow down those that use it.
///
/// ```swift
/// let done = CacheAligned(Atomic(0)), waiting = CacheAligned(Atomic(0))
/// ```
///
/// There are 128 bytes before and after the value, which is how long a line of Apple's processors is.
@frozen public struct CacheAligned<Value: ~Copyable>: ~Copyable {
    @usableFromInline let before = InlineArray<16, UInt64>(repeating: 0)
    public var value: Value
    @usableFromInline let after = InlineArray<16, UInt64>(repeating: 0)

    @_transparent public init(_ value: consuming Value) { self.value = value }
}

extension CacheAligned: Sendable where Value: Sendable & ~Copyable {}

/// A value that nobody else knows, on its way to another thread. That is what lets one that isn't `Sendable` go there.
@frozen @safe public struct Disconnected<Value: ~Copyable>: ~Copyable, Sendable {
    @usableFromInline nonisolated(unsafe) var value: Value

    @_transparent public init(_ value: consuming sending Value) { unsafe self.value = value }

    @_transparent public consuming func consume() -> sending Value { unsafe value }

    /// Puts `newValue` in its place and returns what was there.
    @discardableResult @_transparent public mutating func exchange(newValue: consuming sending Value) -> sending Value {
        let old = unsafe consume value
        self = Disconnected(newValue)
        return old
    }

    /// Uses the value where it is.
    @_transparent public mutating func withValue<Result: ~Copyable, Failure: Error>(
        body: (inout sending Value) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result {
        var value = unsafe consume value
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
