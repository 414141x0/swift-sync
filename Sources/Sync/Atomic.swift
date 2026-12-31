// One value that threads share without a lock.

import Builtin
public import CSync

/// A value that many threads load, store and change, each time in one step.
///
/// It stays where it is, so keep it in a `let` of a class, a global, or a local constant.
///
/// ```swift
/// let served = Atomic(0)
/// served.wrappingAdd(1, ordering: .relaxed)
/// ```
///
/// Each operation is one instruction of the processor. When many threads change the same value all the time, it wanders from core to core;
/// ``PerCore`` is for that.
@frozen @_rawLayout(like: Value.AtomicRepresentation) @_staticExclusiveOnly
public struct Atomic<Value: AtomicRepresentable>: ~Copyable {
    @_transparent @usableFromInline var address: UnsafeMutablePointer<Value.AtomicRepresentation> {
        unsafe UnsafeMutablePointer(Builtin.addressOfRawLayout(self))
    }

    @_transparent public init(_ initialValue: consuming Value) {
        unsafe address.initialize(to: Value.encodeAtomicRepresentation(initialValue))
    }

    @inlinable deinit { _ = unsafe Value.decodeAtomicRepresentation(address.pointee) }
}

extension Atomic: @unchecked Sendable where Value: Sendable {}

extension Atomic {
    @_transparent public borrowing func load(ordering: AtomicLoadOrdering) -> Value {
        unsafe Value.decodeAtomicRepresentation(.load(address, ordering))
    }

    @_transparent public borrowing func store(_ desired: consuming Value, ordering: AtomicStoreOrdering) {
        unsafe Value.AtomicRepresentation.store(address, Value.encodeAtomicRepresentation(desired), ordering)
    }

    /// Stores `desired` and returns what was there.
    @_transparent public borrowing func exchange(_ desired: consuming Value, ordering: AtomicUpdateOrdering) -> Value {
        unsafe Value.decodeAtomicRepresentation(.update(address, .exchange, Value.encodeAtomicRepresentation(desired), ordering))
    }

    /// Stores `desired` if `expected` is there. Returns whether it was, and what was there.
    @_transparent public borrowing func compareExchange(
        expected: consuming Value, desired: consuming Value, ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        compareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.onFailure)
    }

    @_transparent public borrowing func compareExchange(
        expected: consuming Value, desired: consuming Value, successOrdering: AtomicUpdateOrdering, failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let outcome = unsafe Value.AtomicRepresentation.compareExchange(
            address, expected: Value.encodeAtomicRepresentation(expected), desired: Value.encodeAtomicRepresentation(desired), weak: false,
            successOrdering, failureOrdering)
        return (outcome.exchanged, Value.decodeAtomicRepresentation(outcome.original))
    }

    /// As ``compareExchange(expected:desired:ordering:)``, and allowed to fail for no reason. For loops, which try again anyway.
    @_transparent public borrowing func weakCompareExchange(
        expected: consuming Value, desired: consuming Value, ordering: AtomicUpdateOrdering
    ) -> (exchanged: Bool, original: Value) {
        weakCompareExchange(expected: expected, desired: desired, successOrdering: ordering, failureOrdering: ordering.onFailure)
    }

    @_transparent public borrowing func weakCompareExchange(
        expected: consuming Value, desired: consuming Value, successOrdering: AtomicUpdateOrdering, failureOrdering: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Value) {
        let outcome = unsafe Value.AtomicRepresentation.compareExchange(
            address, expected: Value.encodeAtomicRepresentation(expected), desired: Value.encodeAtomicRepresentation(desired), weak: true,
            successOrdering, failureOrdering)
        return (outcome.exchanged, Value.decodeAtomicRepresentation(outcome.original))
    }

    /// Changes the value with whatever `body` does to it, and returns what `body` returns.
    ///
    /// When another thread comes in between, `body` runs again with the new value, so it should do nothing else.
    @_transparent public borrowing func update<Result, Failure: Error>(
        ordering: AtomicUpdateOrdering, _ body: (inout Value) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        var old = unsafe Value.AtomicRepresentation.load(address, .relaxed)
        while true {
            var value = Value.decodeAtomicRepresentation(old)
            let result = try body(&value)
            let outcome = unsafe Value.AtomicRepresentation.compareExchange(
                address, expected: old, desired: Value.encodeAtomicRepresentation(value), weak: true, ordering, .relaxed)
            if outcome.exchanged { return result }
            old = outcome.original
        }
    }
}

// MARK: - Integers

extension Atomic where Value: FixedWidthInteger {
    @_transparent @usableFromInline borrowing func apply(_ operation: AtomicOperation, _ operand: Value, _ ordering: AtomicUpdateOrdering) -> Value {
        unsafe Value.decodeAtomicRepresentation(.update(address, operation, Value.encodeAtomicRepresentation(operand), ordering))
    }

    /// Adds, and starts from the other end when the sum doesn't fit. One instruction, so the first choice for counting.
    @discardableResult @_transparent
    public borrowing func wrappingAdd(_ operand: Value, ordering: AtomicUpdateOrdering) -> (oldValue: Value, newValue: Value) {
        let old = apply(.add, operand, ordering)
        return (old, old &+ operand)
    }

    @discardableResult @_transparent
    public borrowing func wrappingSubtract(_ operand: Value, ordering: AtomicUpdateOrdering) -> (oldValue: Value, newValue: Value) {
        let old = apply(.subtract, operand, ordering)
        return (old, old &- operand)
    }

    /// Adds, and stops the program when the sum doesn't fit. It has to look first, so it takes a few instructions and may have to try again.
    @discardableResult @_transparent
    public borrowing func add(_ operand: Value, ordering: AtomicUpdateOrdering) -> (oldValue: Value, newValue: Value) {
        update(ordering: ordering) { value in
            let old = value
            value += operand
            return (old, value)
        }
    }

    @discardableResult @_transparent
    public borrowing func subtract(_ operand: Value, ordering: AtomicUpdateOrdering) -> (oldValue: Value, newValue: Value) {
        update(ordering: ordering) { value in
            let old = value
            value -= operand
            return (old, value)
        }
    }

    @discardableResult @_transparent
    public borrowing func bitwiseAnd(_ operand: Value, ordering: AtomicUpdateOrdering) -> (oldValue: Value, newValue: Value) {
        let old = apply(.and, operand, ordering)
        return (old, old & operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseOr(_ operand: Value, ordering: AtomicUpdateOrdering) -> (oldValue: Value, newValue: Value) {
        let old = apply(.or, operand, ordering)
        return (old, old | operand)
    }

    @discardableResult @_transparent
    public borrowing func bitwiseXor(_ operand: Value, ordering: AtomicUpdateOrdering) -> (oldValue: Value, newValue: Value) {
        let old = apply(.xor, operand, ordering)
        return (old, old ^ operand)
    }

    /// Leaves the smaller of what is there and `operand`.
    @discardableResult @_transparent
    public borrowing func min(_ operand: Value, ordering: AtomicUpdateOrdering) -> (oldValue: Value, newValue: Value) {
        let old = apply(Value.isSigned ? .signedMin : .unsignedMin, operand, ordering)
        return (old, Swift.min(old, operand))
    }

    /// Leaves the larger of what is there and `operand`.
    @discardableResult @_transparent
    public borrowing func max(_ operand: Value, ordering: AtomicUpdateOrdering) -> (oldValue: Value, newValue: Value) {
        let old = apply(Value.isSigned ? .signedMax : .unsignedMax, operand, ordering)
        return (old, Swift.max(old, operand))
    }
}

// MARK: - Bool

extension Atomic where Value == Bool {
    @discardableResult @_transparent
    public borrowing func logicalAnd(_ operand: Bool, ordering: AtomicUpdateOrdering) -> (oldValue: Bool, newValue: Bool) {
        let old = unsafe UInt8.update(address, .and, operand ? 1 : 0, ordering) != 0
        return (old, old && operand)
    }

    @discardableResult @_transparent
    public borrowing func logicalOr(_ operand: Bool, ordering: AtomicUpdateOrdering) -> (oldValue: Bool, newValue: Bool) {
        let old = unsafe UInt8.update(address, .or, operand ? 1 : 0, ordering) != 0
        return (old, old || operand)
    }

    @discardableResult @_transparent
    public borrowing func logicalXor(_ operand: Bool, ordering: AtomicUpdateOrdering) -> (oldValue: Bool, newValue: Bool) {
        let old = unsafe UInt8.update(address, .xor, operand ? 1 : 0, ordering) != 0
        return (old, old != operand)
    }
}

// MARK: - Waiting for a change

/// The two widths for which the system can put a thread to sleep: `UInt32` and `UInt64`.
public protocol AtomicWaitable: AtomicStorage {
    @unsafe static func _wait(_ address: UnsafeMutablePointer<Self>, _ expected: Self, _ nanoseconds: UInt64) -> Int32
    @unsafe static func _wake(_ address: UnsafeMutablePointer<Self>, all: Bool)
}

extension UInt32: AtomicWaitable {
    @unsafe @inlinable public static func _wait(_ address: UnsafeMutablePointer<Self>, _ expected: Self, _ nanoseconds: UInt64) -> Int32 {
        unsafe csync_wait32(address, expected, nanoseconds)
    }
    @unsafe @inlinable public static func _wake(_ address: UnsafeMutablePointer<Self>, all: Bool) { unsafe csync_wake32(address, all) }
}

extension UInt64: AtomicWaitable {
    @unsafe @inlinable public static func _wait(_ address: UnsafeMutablePointer<Self>, _ expected: Self, _ nanoseconds: UInt64) -> Int32 {
        unsafe csync_wait64(address, expected, nanoseconds)
    }
    @unsafe @inlinable public static func _wake(_ address: UnsafeMutablePointer<Self>, all: Bool) { unsafe csync_wake64(address, all) }
}

extension Atomic where Value.AtomicRepresentation: AtomicWaitable {
    /// Puts this thread to sleep as long as `expected` is there and nobody wakes it. Returns `false` if the time ran out.
    ///
    /// It can also return for no reason, so look at the value again:
    ///
    /// ```swift
    /// while ready.load(ordering: .acquiring) == 0 { ready.wait(whileEqualTo: 0) }
    /// ```
    @discardableResult @inlinable
    public borrowing func wait(whileEqualTo expected: Value, timeoutNanoseconds: UInt64 = .max) -> Bool {
        unsafe Value.AtomicRepresentation._wait(address, Value.encodeAtomicRepresentation(expected), timeoutNanoseconds) != 60  // ETIMEDOUT
    }

    /// Wakes one of the threads that wait here. Change the value first.
    @inlinable public borrowing func wakeOne() { unsafe Value.AtomicRepresentation._wake(address, all: false) }

    /// Wakes all threads that wait here. Change the value first.
    @inlinable public borrowing func wakeAll() { unsafe Value.AtomicRepresentation._wake(address, all: true) }
}

// MARK: - An object that is made once

/// A place for an object that is set once and then stays. For values that aren't objects there is ``OnceCell``.
@frozen @_staticExclusiveOnly @safe
public struct AtomicLazyReference<Instance: AnyObject>: ~Copyable {
    @usableFromInline let storage: Atomic<Unmanaged<Instance>?>

    @inlinable public init() { unsafe storage = Atomic(nil) }
    @inlinable deinit { unsafe storage.load(ordering: .acquiring)?.release() }

    /// The object, or `nil` if there is none yet.
    @inlinable public borrowing func load() -> Instance? { unsafe storage.load(ordering: .acquiring)?.takeUnretainedValue() }

    /// Puts `desired` here unless there is an object already, and returns the one that is here now.
    @inlinable public borrowing func storeIfNil(_ desired: consuming Instance) -> Instance {
        let desired = unsafe Unmanaged.passRetained(desired)
        let outcome = unsafe storage.compareExchange(expected: nil, desired: desired, ordering: .acquiringAndReleasing)
        guard let current = unsafe outcome.original else { return unsafe desired.takeUnretainedValue() }
        unsafe desired.release()
        return unsafe current.takeUnretainedValue()
    }
}

extension AtomicLazyReference: @unchecked Sendable where Instance: Sendable {}
