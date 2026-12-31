// Memory that several threads change at once, each its own part.

/// Memory from which each thread takes the next part, until nothing is left. Every element is given away once, so whoever has a part can change it without a
/// lock, and nothing has to be copied or put together afterwards.
///
/// ```swift
/// pixels.withPortions { portions in    // `pixels` is a `MutableSpan`.
///     // On as many threads as you like, which share the work:
///     portions.forEach(4096) { place, part in for i in part.indices { part[i] = color(at: place.lowerBound + i) } }
/// }
/// ```
///
/// This is what loops on all cores are made of: see `concurrentForEach(partsOf:)` of swift-parallel. As long as it is there, nobody else can use the memory,
/// and it can't stay longer than the memory does.
@safe public struct Portions<Element: ~Copyable>: ~Copyable, ~Escapable {
    @usableFromInline let start: UnsafeMutablePointer<Element>?
    /// How many elements there were at first.
    public let count: Int
    // Only moves forward, which is why nobody gets what another one has.
    @usableFromInline let taken = Atomic<Int>(0)

    /// Gives away all elements of `span`. `withPortions` is easier; this is for `async` code, which hands it to a function that borrows it.
    @_lifetime(&span) @inlinable public init(_ span: inout MutableSpan<Element>) {
        count = span.count
        unsafe start = span.withUnsafeMutableBufferPointer { $0.baseAddress }
    }

    /// Whether nothing is left. If there is something, another thread may be quicker.
    @inlinable public var isEmpty: Bool { taken.load(ordering: .relaxed) >= count }

    /// Takes the next `size` elements, or as many as are left, and runs `body` with their places among all elements and themselves.
    /// - Returns: What `body` returns, or `nil` if nothing is left.
    @inlinable public borrowing func takeNext<Result: ~Copyable, Failure: Error>(
        _ size: Int, _ body: (Range<Int>, inout MutableSpan<Element>) throws(Failure) -> sending Result
    ) throws(Failure) -> sending Result? {
        precondition(size > 0, "A part has at least one element")
        var at = taken.load(ordering: .relaxed)
        while at < count {
            let end = at + Swift.min(size, count - at), result = taken.weakCompareExchange(expected: at, desired: end, ordering: .relaxed)
            if result.exchanged {
                var part = unsafe MutableSpan(_unsafeStart: start! + at, count: end - at)
                return try body(at..<end, &part)
            }
            at = result.original
        }
        return nil
    }

    /// Takes parts of `size` elements until nothing is left. Other threads can do the same meanwhile. After an error, nobody gets any more.
    @inlinable public borrowing func forEach<Failure: Error>(
        _ size: Int, _ body: (Range<Int>, inout MutableSpan<Element>) throws(Failure) -> Void
    ) throws(Failure) {
        do throws(Failure) {
            while try takeNext(size, { place, part throws(Failure) in try body(place, &part); return true }) != nil {}
        } catch { close(); throw error }
    }

    /// Gives away nothing more. Parts that somebody has stay theirs.
    @inlinable public borrowing func close() { taken.store(count, ordering: .relaxed) }
}

extension MutableSpan where Element: ~Copyable {
    /// Lets several threads share these elements out among themselves while `body` runs.
    @inlinable public mutating func withPortions<Result: ~Copyable, Failure: Error>(
        _ body: (borrowing Portions<Element>) throws(Failure) -> Result
    ) throws(Failure) -> Result {
        try body(Portions(&self))
    }
}

/// A part goes from one thread to another, so its elements must be able to.
extension Portions: @unchecked Sendable where Element: Sendable & ~Copyable {}
