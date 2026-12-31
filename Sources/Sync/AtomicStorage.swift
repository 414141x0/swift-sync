// The five widths that the processor changes in one step.

public import CSync

/// What an atomic operation does to the value in memory.
@frozen public struct AtomicOperation: Sendable {
    @usableFromInline let number: Int32
    @_transparent @usableFromInline init(_ number: Int) { self.number = Int32(truncatingIfNeeded: number) }

    @_transparent public static var exchange: Self { Self(csync_exchange) }
    @_transparent public static var add: Self { Self(csync_add) }
    @_transparent public static var subtract: Self { Self(csync_subtract) }
    @_transparent public static var and: Self { Self(csync_and) }
    @_transparent public static var or: Self { Self(csync_or) }
    @_transparent public static var xor: Self { Self(csync_xor) }
    @_transparent public static var signedMin: Self { Self(csync_signed_min) }
    @_transparent public static var signedMax: Self { Self(csync_signed_max) }
    @_transparent public static var unsignedMin: Self { Self(csync_unsigned_min) }
    @_transparent public static var unsignedMax: Self { Self(csync_unsigned_max) }
}

/// Bits that the processor can load, store and change in one step: `UInt8`, `UInt16`, `UInt32`, `UInt64` and `UInt128`.
///
/// There is nothing to conform to it: a type that wants to be atomic says as which of these with ``AtomicRepresentable``.
public protocol AtomicStorage: BitwiseCopyable, Sendable {
    @unsafe static func load(_ address: UnsafePointer<Self>, _ ordering: AtomicLoadOrdering) -> Self
    @unsafe static func store(_ address: UnsafeMutablePointer<Self>, _ value: Self, _ ordering: AtomicStoreOrdering)
    /// Returns what was there before.
    @unsafe static func update(_ address: UnsafeMutablePointer<Self>, _ operation: AtomicOperation, _ operand: Self, _ ordering: AtomicUpdateOrdering) -> Self
    @unsafe static func compareExchange(
        _ address: UnsafeMutablePointer<Self>, expected: Self, desired: Self, weak: Bool, _ success: AtomicUpdateOrdering, _ failure: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Self)
}

extension UInt8: AtomicStorage {
    @unsafe @_transparent public static func load(_ address: UnsafePointer<Self>, _ ordering: AtomicLoadOrdering) -> Self {
        unsafe csync_load8(address, ordering.order)
    }
    @unsafe @_transparent public static func store(_ address: UnsafeMutablePointer<Self>, _ value: Self, _ ordering: AtomicStoreOrdering) {
        unsafe csync_store8(address, value, ordering.order)
    }
    @unsafe @_transparent public static func update(_ address: UnsafeMutablePointer<Self>, _ operation: AtomicOperation, _ operand: Self, _ ordering: AtomicUpdateOrdering) -> Self {
        unsafe csync_update8(address, operation.number, operand, ordering.order)
    }
    @unsafe @_transparent public static func compareExchange(
        _ address: UnsafeMutablePointer<Self>, expected: Self, desired: Self, weak: Bool, _ success: AtomicUpdateOrdering, _ failure: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Self) {
        let outcome = unsafe csync_compare_exchange8(address, expected, desired, weak, success.order, failure.order)
        return (outcome.exchanged, outcome.original)
    }
}

extension UInt16: AtomicStorage {
    @unsafe @_transparent public static func load(_ address: UnsafePointer<Self>, _ ordering: AtomicLoadOrdering) -> Self {
        unsafe csync_load16(address, ordering.order)
    }
    @unsafe @_transparent public static func store(_ address: UnsafeMutablePointer<Self>, _ value: Self, _ ordering: AtomicStoreOrdering) {
        unsafe csync_store16(address, value, ordering.order)
    }
    @unsafe @_transparent public static func update(_ address: UnsafeMutablePointer<Self>, _ operation: AtomicOperation, _ operand: Self, _ ordering: AtomicUpdateOrdering) -> Self {
        unsafe csync_update16(address, operation.number, operand, ordering.order)
    }
    @unsafe @_transparent public static func compareExchange(
        _ address: UnsafeMutablePointer<Self>, expected: Self, desired: Self, weak: Bool, _ success: AtomicUpdateOrdering, _ failure: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Self) {
        let outcome = unsafe csync_compare_exchange16(address, expected, desired, weak, success.order, failure.order)
        return (outcome.exchanged, outcome.original)
    }
}

extension UInt32: AtomicStorage {
    @unsafe @_transparent public static func load(_ address: UnsafePointer<Self>, _ ordering: AtomicLoadOrdering) -> Self {
        unsafe csync_load32(address, ordering.order)
    }
    @unsafe @_transparent public static func store(_ address: UnsafeMutablePointer<Self>, _ value: Self, _ ordering: AtomicStoreOrdering) {
        unsafe csync_store32(address, value, ordering.order)
    }
    @unsafe @_transparent public static func update(_ address: UnsafeMutablePointer<Self>, _ operation: AtomicOperation, _ operand: Self, _ ordering: AtomicUpdateOrdering) -> Self {
        unsafe csync_update32(address, operation.number, operand, ordering.order)
    }
    @unsafe @_transparent public static func compareExchange(
        _ address: UnsafeMutablePointer<Self>, expected: Self, desired: Self, weak: Bool, _ success: AtomicUpdateOrdering, _ failure: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Self) {
        let outcome = unsafe csync_compare_exchange32(address, expected, desired, weak, success.order, failure.order)
        return (outcome.exchanged, outcome.original)
    }
}

extension UInt64: AtomicStorage {
    @unsafe @_transparent public static func load(_ address: UnsafePointer<Self>, _ ordering: AtomicLoadOrdering) -> Self {
        unsafe csync_load64(address, ordering.order)
    }
    @unsafe @_transparent public static func store(_ address: UnsafeMutablePointer<Self>, _ value: Self, _ ordering: AtomicStoreOrdering) {
        unsafe csync_store64(address, value, ordering.order)
    }
    @unsafe @_transparent public static func update(_ address: UnsafeMutablePointer<Self>, _ operation: AtomicOperation, _ operand: Self, _ ordering: AtomicUpdateOrdering) -> Self {
        unsafe csync_update64(address, operation.number, operand, ordering.order)
    }
    @unsafe @_transparent public static func compareExchange(
        _ address: UnsafeMutablePointer<Self>, expected: Self, desired: Self, weak: Bool, _ success: AtomicUpdateOrdering, _ failure: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Self) {
        let outcome = unsafe csync_compare_exchange64(address, expected, desired, weak, success.order, failure.order)
        return (outcome.exchanged, outcome.original)
    }
}

extension UInt128: AtomicStorage {
    @_transparent @usableFromInline init(_ pair: csync_pair) { self = Self(pair.high) << 64 | Self(pair.low) }
    @_transparent @usableFromInline var pair: csync_pair { csync_pair(low: UInt64(truncatingIfNeeded: self), high: UInt64(truncatingIfNeeded: self >> 64)) }

    @unsafe @_transparent public static func load(_ address: UnsafePointer<Self>, _ ordering: AtomicLoadOrdering) -> Self {
        unsafe Self(csync_load128(UnsafeRawPointer(address).assumingMemoryBound(to: csync_pair.self), ordering.order))
    }
    @unsafe @_transparent public static func store(_ address: UnsafeMutablePointer<Self>, _ value: Self, _ ordering: AtomicStoreOrdering) {
        unsafe csync_store128(UnsafeMutableRawPointer(address).assumingMemoryBound(to: csync_pair.self), value.pair, ordering.order)
    }
    /// The processor has no arithmetic for this width, so everything but an exchange tries until nobody else came between.
    @unsafe @_transparent public static func update(_ address: UnsafeMutablePointer<Self>, _ operation: AtomicOperation, _ operand: Self, _ ordering: AtomicUpdateOrdering) -> Self {
        if operation.number == AtomicOperation.exchange.number {
            return unsafe Self(csync_exchange128(UnsafeMutableRawPointer(address).assumingMemoryBound(to: csync_pair.self), operand.pair, ordering.order))
        }
        return unsafe updateStepwise(address, operation, operand, ordering)
    }
    @unsafe @_transparent public static func compareExchange(
        _ address: UnsafeMutablePointer<Self>, expected: Self, desired: Self, weak: Bool, _ success: AtomicUpdateOrdering, _ failure: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Self) {
        let outcome = unsafe csync_compare_exchange128(
            UnsafeMutableRawPointer(address).assumingMemoryBound(to: csync_pair.self), expected.pair, desired.pair, weak, success.order, failure.order)
        return (outcome.exchanged, Self(outcome.original))
    }

    @unsafe @inlinable static func updateStepwise(
        _ address: UnsafeMutablePointer<Self>, _ operation: AtomicOperation, _ operand: Self, _ ordering: AtomicUpdateOrdering
    ) -> Self {
        var old = unsafe load(address, .relaxed)
        while true {
            let new = switch operation.number {
            case AtomicOperation.add.number: old &+ operand
            case AtomicOperation.subtract.number: old &- operand
            case AtomicOperation.and.number: old & operand
            case AtomicOperation.or.number: old | operand
            case AtomicOperation.xor.number: old ^ operand
            case AtomicOperation.signedMin.number: Self(bitPattern: Swift.min(Int128(bitPattern: old), Int128(bitPattern: operand)))
            case AtomicOperation.signedMax.number: Self(bitPattern: Swift.max(Int128(bitPattern: old), Int128(bitPattern: operand)))
            case AtomicOperation.unsignedMin.number: Swift.min(old, operand)
            default: Swift.max(old, operand)
            }
            let outcome = unsafe compareExchange(address, expected: old, desired: new, weak: true, ordering, .relaxed)
            if outcome.exchanged { return old }
            old = outcome.original
        }
    }
}

/// `Atomic<Never>` can be named, in generic code for example, and never made.
extension Never: AtomicStorage {
    @unsafe public static func load(_ address: UnsafePointer<Never>, _ ordering: AtomicLoadOrdering) -> Never { fatalError() }
    @unsafe public static func store(_ address: UnsafeMutablePointer<Never>, _ value: Never, _ ordering: AtomicStoreOrdering) {}
    @unsafe public static func update(_ address: UnsafeMutablePointer<Never>, _ operation: AtomicOperation, _ operand: Never, _ ordering: AtomicUpdateOrdering) -> Never {}
    @unsafe public static func compareExchange(
        _ address: UnsafeMutablePointer<Never>, expected: Never, desired: Never, weak: Bool, _ success: AtomicUpdateOrdering, _ failure: AtomicLoadOrdering
    ) -> (exchanged: Bool, original: Never) {}
}
