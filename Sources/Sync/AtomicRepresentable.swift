// What can be atomic: everything that the standard library allows, and 128-bit integers.

/// A type whose values fit into something that the processor can change in one step.
///
/// An enum or struct with a raw value needs no more than to say so:
///
/// ```swift
/// enum Light: UInt8, AtomicRepresentable { case red, amber, green }
/// let light = Atomic(Light.red)
/// light.store(.green, ordering: .releasing)
/// ```
///
/// Other types say how they become one of the widths and back.
public protocol AtomicRepresentable {
    /// `UInt8.AtomicRepresentation` and so on; ``WordPair`` has the widest.
    associatedtype AtomicRepresentation: AtomicStorage
    static func encodeAtomicRepresentation(_ value: consuming Self) -> AtomicRepresentation
    static func decodeAtomicRepresentation(_ representation: consuming AtomicRepresentation) -> Self
}

/// A type of which an `Optional` can be atomic as well, as it has a value to spare that means `nil`.
public protocol AtomicOptionalRepresentable: AtomicRepresentable {
    associatedtype AtomicOptionalRepresentation: AtomicStorage
    static func encodeAtomicOptionalRepresentation(_ value: consuming Self?) -> AtomicOptionalRepresentation
    static func decodeAtomicOptionalRepresentation(_ representation: consuming AtomicOptionalRepresentation) -> Self?
}

extension Optional: AtomicRepresentable where Wrapped: AtomicOptionalRepresentable {
    public typealias AtomicRepresentation = Wrapped.AtomicOptionalRepresentation
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Wrapped?) -> AtomicRepresentation {
        Wrapped.encodeAtomicOptionalRepresentation(value)
    }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming AtomicRepresentation) -> Wrapped? {
        Wrapped.decodeAtomicOptionalRepresentation(representation)
    }
}

extension RawRepresentable where Self: AtomicRepresentable, RawValue: AtomicRepresentable {
    public typealias AtomicRepresentation = RawValue.AtomicRepresentation
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Self) -> RawValue.AtomicRepresentation {
        RawValue.encodeAtomicRepresentation(value.rawValue)
    }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming RawValue.AtomicRepresentation) -> Self {
        Self(rawValue: RawValue.decodeAtomicRepresentation(representation))!
    }
}

extension RawRepresentable where Self: AtomicOptionalRepresentable, RawValue: AtomicOptionalRepresentable {
    public typealias AtomicOptionalRepresentation = RawValue.AtomicOptionalRepresentation
    @_transparent public static func encodeAtomicOptionalRepresentation(_ value: consuming Self?) -> RawValue.AtomicOptionalRepresentation {
        if let value { RawValue.encodeAtomicOptionalRepresentation(value.rawValue) } else { RawValue.encodeAtomicOptionalRepresentation(nil) }
    }
    @_transparent public static func decodeAtomicOptionalRepresentation(_ representation: consuming RawValue.AtomicOptionalRepresentation) -> Self? {
        if let value = RawValue.decodeAtomicOptionalRepresentation(representation) { Self(rawValue: value) } else { nil }
    }
}

// MARK: - Numbers

extension UInt8: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UInt8) -> UInt8 { value }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt8) -> UInt8 { representation }
}
extension UInt16: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UInt16) -> UInt16 { value }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt16) -> UInt16 { representation }
}
extension UInt32: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UInt32) -> UInt32 { value }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt32) -> UInt32 { representation }
}
extension UInt64: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UInt64) -> UInt64 { value }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt64) -> UInt64 { representation }
}
extension UInt128: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UInt128) -> UInt128 { value }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt128) -> UInt128 { representation }
}
extension Int8: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Int8) -> UInt8 { UInt8(bitPattern: value) }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt8) -> Int8 { Int8(bitPattern: representation) }
}
extension Int16: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Int16) -> UInt16 { UInt16(bitPattern: value) }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt16) -> Int16 { Int16(bitPattern: representation) }
}
extension Int32: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Int32) -> UInt32 { UInt32(bitPattern: value) }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt32) -> Int32 { Int32(bitPattern: representation) }
}
extension Int64: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Int64) -> UInt64 { UInt64(bitPattern: value) }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt64) -> Int64 { Int64(bitPattern: representation) }
}
extension Int128: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Int128) -> UInt128 { UInt128(bitPattern: value) }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt128) -> Int128 { Int128(bitPattern: representation) }
}
extension UInt: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UInt) -> UInt64 { UInt64(value) }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt64) -> UInt { UInt(truncatingIfNeeded: representation) }
}
extension Int: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Int) -> UInt64 { UInt64(bitPattern: Int64(value)) }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt64) -> Int { Int(truncatingIfNeeded: representation) }
}
extension Float16: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Float16) -> UInt16 { value.bitPattern }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt16) -> Float16 { Float16(bitPattern: representation) }
}
extension Float: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Float) -> UInt32 { value.bitPattern }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt32) -> Float { Float(bitPattern: representation) }
}
extension Double: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Double) -> UInt64 { value.bitPattern }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt64) -> Double { Double(bitPattern: representation) }
}
extension Bool: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Bool) -> UInt8 { value ? 1 : 0 }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt8) -> Bool { representation & 1 != 0 }
}
extension Duration: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Duration) -> UInt128 { UInt128(bitPattern: value.attoseconds) }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt128) -> Duration { Duration(attoseconds: Int128(bitPattern: representation)) }
}
extension Never: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Never) -> Never {  }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming Never) -> Never {  }
}

/// Two words that change together: a pointer and the number of times it changed, a range, a length and a place.
@frozen public struct WordPair: Hashable, Comparable, Sendable, CustomStringConvertible {
    public var first: UInt
    public var second: UInt
    @_transparent public init(first: UInt, second: UInt) { (self.first, self.second) = (first, second) }
    @_transparent public static func < (left: Self, right: Self) -> Bool { (left.first, left.second) < (right.first, right.second) }
    public var description: String { "WordPair(first: \(first), second: \(second))" }
}
extension WordPair: AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming WordPair) -> UInt128 { UInt128(value.second) << 64 | UInt128(value.first) }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt128) -> WordPair {
        let both = representation
        return WordPair(first: UInt(truncatingIfNeeded: both), second: UInt(truncatingIfNeeded: both >> 64))
    }
}

// MARK: - Addresses

/// What is an address and nothing else, so that zero is left for `nil`.
public protocol _AtomicAddress: AtomicOptionalRepresentable where AtomicRepresentation == UInt64, AtomicOptionalRepresentation == UInt64 {
    var _address: UInt64 { get }
    static func _at(_ address: UInt64) -> Self?
}

extension _AtomicAddress {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming Self) -> UInt64 { value._address }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt64) -> Self { _at(representation)! }
    @_transparent public static func encodeAtomicOptionalRepresentation(_ value: consuming Self?) -> UInt64 {
        if let value { value._address } else { 0 }
    }
    @_transparent public static func decodeAtomicOptionalRepresentation(_ representation: consuming UInt64) -> Self? { _at(representation) }
}

extension UnsafePointer: @unsafe _AtomicAddress where Pointee: ~Copyable {
    @_transparent public var _address: UInt64 { UInt64(UInt(bitPattern: self)) }
    @_transparent public static func _at(_ address: UInt64) -> Self? { unsafe Self(bitPattern: UInt(address)) }
}
extension UnsafeMutablePointer: @unsafe _AtomicAddress where Pointee: ~Copyable {
    @_transparent public var _address: UInt64 { UInt64(UInt(bitPattern: self)) }
    @_transparent public static func _at(_ address: UInt64) -> Self? { unsafe Self(bitPattern: UInt(address)) }
}
extension UnsafeRawPointer: @unsafe _AtomicAddress {
    @_transparent public var _address: UInt64 { UInt64(UInt(bitPattern: self)) }
    @_transparent public static func _at(_ address: UInt64) -> Self? { unsafe Self(bitPattern: UInt(address)) }
}
extension UnsafeMutableRawPointer: @unsafe _AtomicAddress {
    @_transparent public var _address: UInt64 { UInt64(UInt(bitPattern: self)) }
    @_transparent public static func _at(_ address: UInt64) -> Self? { unsafe Self(bitPattern: UInt(address)) }
}
extension OpaquePointer: @unsafe _AtomicAddress {
    @_transparent public var _address: UInt64 { UInt64(UInt(bitPattern: self)) }
    @_transparent public static func _at(_ address: UInt64) -> Self? { unsafe Self(bitPattern: UInt(address)) }
}
extension Unmanaged: @unsafe _AtomicAddress {
    @_transparent public var _address: UInt64 { unsafe UInt64(UInt(bitPattern: toOpaque())) }
    @_transparent public static func _at(_ address: UInt64) -> Self? {
        if let address = unsafe UnsafeRawPointer(bitPattern: UInt(address)) { unsafe Self.fromOpaque(address) } else { nil }
    }
}
extension ObjectIdentifier: _AtomicAddress {
    @_transparent public var _address: UInt64 { UInt64(UInt(bitPattern: self)) }
    @_transparent public static func _at(_ address: UInt64) -> Self? { address == 0 ? nil : unsafe unsafeBitCast(address, to: Self.self) }
}

extension UnsafeBufferPointer: @unsafe AtomicRepresentable where Element: ~Copyable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UnsafeBufferPointer<Element>) -> UInt128 {
        let value = unsafe value
        return WordPair.encodeAtomicRepresentation(WordPair(first: UInt(bitPattern: value.baseAddress), second: UInt(bitPattern: value.count)))
    }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt128) -> UnsafeBufferPointer<Element> {
        let pair = WordPair.decodeAtomicRepresentation(representation)
        return unsafe UnsafeBufferPointer<Element>(start: UnsafePointer<Element>(bitPattern: pair.first), count: Int(bitPattern: pair.second))
    }
}
extension UnsafeMutableBufferPointer: @unsafe AtomicRepresentable where Element: ~Copyable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UnsafeMutableBufferPointer<Element>) -> UInt128 {
        let value = unsafe value
        return WordPair.encodeAtomicRepresentation(WordPair(first: UInt(bitPattern: value.baseAddress), second: UInt(bitPattern: value.count)))
    }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt128) -> UnsafeMutableBufferPointer<Element> {
        let pair = WordPair.decodeAtomicRepresentation(representation)
        return unsafe UnsafeMutableBufferPointer<Element>(start: UnsafeMutablePointer<Element>(bitPattern: pair.first), count: Int(bitPattern: pair.second))
    }
}
extension UnsafeRawBufferPointer: @unsafe AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UnsafeRawBufferPointer) -> UInt128 {
        let value = unsafe value
        return WordPair.encodeAtomicRepresentation(WordPair(first: UInt(bitPattern: value.baseAddress), second: UInt(bitPattern: value.count)))
    }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt128) -> UnsafeRawBufferPointer {
        let pair = WordPair.decodeAtomicRepresentation(representation)
        return unsafe UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: pair.first), count: Int(bitPattern: pair.second))
    }
}
extension UnsafeMutableRawBufferPointer: @unsafe AtomicRepresentable {
    @_transparent public static func encodeAtomicRepresentation(_ value: consuming UnsafeMutableRawBufferPointer) -> UInt128 {
        let value = unsafe value
        return WordPair.encodeAtomicRepresentation(WordPair(first: UInt(bitPattern: value.baseAddress), second: UInt(bitPattern: value.count)))
    }
    @_transparent public static func decodeAtomicRepresentation(_ representation: consuming UInt128) -> UnsafeMutableRawBufferPointer {
        let pair = WordPair.decodeAtomicRepresentation(representation)
        return unsafe UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer(bitPattern: pair.first), count: Int(bitPattern: pair.second))
    }
}
