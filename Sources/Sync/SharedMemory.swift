// Memory that threads go through by address, as those of a GPU do.

import CSync

/// Memory in pieces that any number of threads read and change at the same time, wherever they like.
///
/// ```swift
/// let memory = SharedMemory()
/// let numbers = memory.allocate(byteCount: 4096)!      // an address, as light as a number
/// memory[numbers].store(3 as UInt32, at: 8)
/// memory[numbers + 8].load(as: UInt32.self)             // 3
/// ```
///
/// An address is a number of 64 bits that can be kept anywhere, also in this memory. It says which piece it means and where in there, so one that leads nowhere
/// is found out: what is read there is zero, and what is written there is gone. That is what programs need that were made for a GPU, or that nobody has checked.
///
/// Numbers of up to eight bytes at multiples of their size are never torn apart. Apart from that nobody promises anything: who reads what another thread is just
/// writing gets one or the other, in any order. `update` is for what has to be right, and ``atomicMemoryFence(ordering:)`` for the order. If every thread has a
/// part of its own, ``Portions`` needs no address.
@safe public final class SharedMemory: Sendable {
    @safe @usableFromInline struct Piece {
        @usableFromInline let start: UnsafeMutableRawPointer?
        @usableFromInline let byteCount: Int
        init(start: UnsafeMutableRawPointer?, byteCount: Int) { unsafe self.start = start; self.byteCount = byteCount }
    }
    /// How many pieces there can be at once, and how large one can be.
    public static var mostPieces: Int { 1 << 20 }
    public static var mostBytes: Int { 1 << 40 }

    // Who looks up a piece doesn't wait for anybody: the table stays where it is, and nobody asks for a piece that isn't there yet.
    @usableFromInline nonisolated(unsafe) let pieces: UnsafeMutablePointer<Piece>
    private struct Books { var free: [Int] = [], used = 1 }
    private let books = Mutex(Books())

    public init() {
        let size = Self.mostPieces * MemoryLayout<Piece>.stride
        // The system gives pages of zeros, and only those that somebody touches.
        guard let table = unsafe csync_pages(size) else { fatalError("There is no room for a table of addresses") }
        unsafe pieces = table.bindMemory(to: Piece.self, capacity: Self.mostPieces)
    }
    deinit {
        for n in 1..<books.withLock({ $0.used }) { unsafe Self.giveBack(pieces[n]) }
        unsafe csync_give_back(pieces, Self.mostPieces * MemoryLayout<Piece>.stride)
    }

    /// A new piece full of zeros, at a multiple of 128 bytes. `nil` if there is no room.
    public func allocate(byteCount: Int) -> UInt64? {
        precondition(byteCount >= 0, "A piece has no less than nothing")
        guard byteCount <= Self.mostBytes else { return nil }
        if byteCount == 0 { return add(unsafe Piece(start: nil, byteCount: 0)) }
        if byteCount >= Self.fewest { return unsafe csync_pages(byteCount).flatMap { unsafe add(Piece(start: $0, byteCount: byteCount)) } }
        let start = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 128)
        unsafe start.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
        return add(unsafe Piece(start: start, byteCount: byteCount))
    }
    /// A file as a piece. Parts of it come into memory when somebody looks at them, and the system can let go of them again. What is changed is changed here, and not in the file.
    public func map(file path: String) -> UInt64? {
        var size = 0
        guard let start = path.withCString({ unsafe csync_map($0, &size) }) else { return nil }
        // What is smaller than this wasn't made of pages, as far as `free` knows.
        if size >= Self.fewest { return add(unsafe Piece(start: start, byteCount: size)) }
        defer { unsafe csync_give_back(start, size) }
        guard let small = allocate(byteCount: size) else { return nil }
        unsafe pieces[Self.number(small)].start!.copyMemory(from: start, byteCount: size)
        return small
    }
    /// Gives a piece back. Nobody may be using it. Its addresses lead nowhere from then on, until the same number stands for another piece.
    public func free(_ address: UInt64) {
        let n = Self.number(address)
        books.withLock { b in
            guard n > 0, n < b.used, unsafe pieces[n].start != nil || !b.free.contains(n) else { return }
            let old = unsafe pieces[n]
            unsafe pieces[n] = Piece(start: nil, byteCount: 0)
            b.free.append(n)
            Self.giveBack(old)
        }
    }

    /// What is from an address on to the end of its piece. There is nothing if it leads nowhere.
    @inlinable public subscript(address: UInt64) -> SharedBytes {
        @_lifetime(borrow self) @inline(__always) get {
            let n = Self.number(address), offset = Int(truncatingIfNeeded: address & UInt64(Self.mostBytes &- 1))
            guard n < Self.mostPieces else { return unsafe SharedBytes(start: nil, byteCount: 0) }
            let piece = unsafe pieces[n]
            guard let start = unsafe piece.start, offset <= piece.byteCount else { return unsafe SharedBytes(start: nil, byteCount: 0) }
            return unsafe SharedBytes(start: start + offset, byteCount: piece.byteCount &- offset)
        }
    }

    private func add(_ piece: Piece) -> UInt64? {
        let n = books.withLock { b -> Int? in
            // The one that has been free for the longest time, so that old addresses lead nowhere for long.
            if b.free.count > 64 || b.used == Self.mostPieces { return b.free.isEmpty ? nil : b.free.removeFirst() }
            b.used += 1
            return b.used - 1
        }
        guard let n else { Self.giveBack(piece); return nil }
        unsafe pieces[n] = piece
        return UInt64(n) << 40
    }
    /// From so many bytes on, a piece is made of whole pages.
    private static var fewest: Int { 1 << 16 }
    private static func giveBack(_ p: Piece) {
        guard let start = unsafe p.start else { return }
        if p.byteCount >= fewest { unsafe csync_give_back(start, p.byteCount) } else { unsafe start.deallocate() }
    }
    @inlinable @inline(__always) static func number(_ address: UInt64) -> Int { Int(truncatingIfNeeded: address >> 40) }
}

/// A piece of ``SharedMemory``, or the rest of one.
@frozen @safe public struct SharedBytes: ~Escapable, Copyable {
    @usableFromInline let start: UnsafeMutableRawPointer?
    public let byteCount: Int
    @unsafe @_lifetime(immortal) @_transparent @usableFromInline init(start: UnsafeMutableRawPointer?, byteCount: Int) { unsafe self.start = start; self.byteCount = byteCount }

    /// Whether so many bytes are there from `offset` on.
    @_transparent public func contains(_ count: Int, at offset: Int) -> Bool { offset >= 0 && count >= 0 && offset <= byteCount &- count }

    /// What is there, or `outside` if not all of it is.
    @_transparent public func load<T: ConvertibleFromBytes>(at offset: Int = 0, as type: T.Type = T.self, else outside: T) -> T {
        contains(MemoryLayout<T>.size, at: offset) ? unsafe start.unsafelyUnwrapped.loadUnaligned(fromByteOffset: offset, as: T.self) : outside
    }
    @_transparent public func load<T: ConvertibleFromBytes & ExpressibleByIntegerLiteral>(at offset: Int = 0, as type: T.Type = T.self) -> T { load(at: offset, else: 0) }
    /// Puts a value there. If not all of it would be inside, nothing happens, and it returns `false`.
    @discardableResult @_transparent public func store<T: ConvertibleToBytes & BitwiseCopyable>(_ value: T, at offset: Int = 0) -> Bool {
        guard contains(MemoryLayout<T>.size, at: offset) else { return false }
        unsafe start.unsafelyUnwrapped.storeBytes(of: value, toByteOffset: offset, as: T.self)
        return true
    }

    /// Changes a number without losing what other threads do to it, and returns what was there. `nil` if it isn't inside, or not at a multiple of its size.
    @discardableResult @inlinable public func update<T: AtomicStorage>(_ operation: AtomicOperation, _ x: T, at offset: Int = 0, ordering: AtomicUpdateOrdering) -> T? {
        guard let place = unsafe place(of: T.self, at: offset) else { return nil }
        return unsafe T.update(place, operation, x, ordering)
    }
    /// Puts `desired` there if `expected` is there. May fail now and then even so, if it is `weak`.
    @inlinable public func compareExchange<T: AtomicStorage>(expected: T, desired: T, at offset: Int = 0, weak: Bool = false, ordering: AtomicUpdateOrdering) -> (exchanged: Bool, original: T)? {
        guard let place = unsafe place(of: T.self, at: offset) else { return nil }
        return unsafe T.compareExchange(place, expected: expected, desired: desired, weak: weak, ordering, .relaxed)
    }
    @inlinable func place<T>(of type: T.Type, at offset: Int) -> UnsafeMutablePointer<T>? {
        guard contains(MemoryLayout<T>.size, at: offset), let start = unsafe start, unsafe UInt(bitPattern: start + offset) % UInt(MemoryLayout<T>.alignment) == 0 else { return nil }
        return unsafe (start + offset).assumingMemoryBound(to: T.self)
    }

    /// Copies the first bytes to somewhere else. If there are fewer, nothing happens, and it returns `false`.
    @inlinable public func read(into bytes: inout MutableRawSpan) -> Bool {
        let n = bytes.byteCount
        guard contains(n, at: 0) else { return false }
        if n > 0 { bytes.withUnsafeMutableBytes { to in unsafe to.baseAddress!.copyMemory(from: start.unsafelyUnwrapped, byteCount: n) } }
        return true
    }
    /// Copies bytes to the start. If there isn't enough room, nothing happens, and it returns `false`.
    @discardableResult @inlinable public func write(_ bytes: RawSpan) -> Bool {
        let n = bytes.byteCount
        guard contains(n, at: 0) else { return false }
        if n > 0 { bytes.withUnsafeBytes { from in unsafe start.unsafelyUnwrapped.copyMemory(from: from.baseAddress!, byteCount: n) } }
        return true
    }
    /// Hands out the first bytes to be read, without a copy. No other thread may change them meanwhile: nobody checks that.
    /// - Returns: What `body` returns, or `nil` if there are fewer.
    @inlinable public func withSpan<Result: ~Copyable, Failure: Error>(_ count: Int, _ body: (RawSpan) throws(Failure) -> Result) throws(Failure) -> Result? {
        guard contains(count, at: 0) else { return nil }
        let bytes = unsafe RawSpan(_unsafeStart: UnsafeRawPointer(start ?? UnsafeMutableRawPointer(bitPattern: 128)!), byteCount: count)
        return try body(bytes)
    }
    /// Hands out the first bytes as memory of one's own, without a copy. No other thread may look at them meanwhile: nobody checks that.
    /// - Returns: What `body` returns, or `nil` if there are fewer.
    @inlinable public func withBytes<Result: ~Copyable, Failure: Error>(_ count: Int, _ body: (inout MutableRawSpan) throws(Failure) -> Result) throws(Failure) -> Result? {
        guard contains(count, at: 0) else { return nil }
        var bytes = unsafe MutableRawSpan(_unsafeStart: start ?? UnsafeMutableRawPointer(bitPattern: 128)!, byteCount: count)
        return try body(&bytes)
    }
}
extension SharedBytes: @unchecked Sendable {}
