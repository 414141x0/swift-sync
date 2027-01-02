import Sync
import Testing

@Suite("Shared memory") struct SharedMemoryTests {
    @Test("What is written is there, and nothing is beyond the end") func places() throws {
        let memory = SharedMemory(), a = try #require(memory.allocate(byteCount: 40)), b = try #require(memory.allocate(byteCount: 1 << 20))
        func put(_ x: UInt32, _ address: UInt64, _ offset: Int = 0) -> Bool { memory[address].store(x, at: offset) }
        func number(_ address: UInt64, _ offset: Int = 0) -> UInt32 { memory[address].load(at: offset) }
        func count(_ address: UInt64) -> Int { memory[address].byteCount }
        let last = put(7, a, 36), beyond = put(7, a, 37), before = put(7, a + 8, -4)
        #expect(last && !beyond && !before)
        #expect(number(a + 36) == 7 && number(a, 36) == 7 && number(a, 40) == 0)
        #expect(count(a + 36) == 4)
        let others = memory[a].load(at: 32, else: SIMD4<Float>(repeating: 5))
        #expect(others == SIMD4(repeating: 5))
        let end: UInt64 = b + 1 << 20
        memory[b].store(SIMD4<Float>(1, 2, 3, 4), at: 1 << 20 - 16)
        #expect(number(end - 8) == Float(3).bitPattern)
        for nowhere in [0, 12, UInt64.max, a + 41, 999 << 40] { #expect(count(nowhere) == 0) }
        memory.free(a)
        #expect(number(a + 36) == 0)
        memory.free(a)
        #expect(count(b) == 1 << 20)
    }
    @Test("Pieces come and go") func pieces() throws {
        let memory = SharedMemory()
        var all: [(UInt64, UInt64)] = []
        for i in 0..<1000 {
            let a = try #require(memory.allocate(byteCount: 8 + i * 97))
            memory[a].store(UInt64(i), at: i * 97)
            all.append((a, UInt64(i)))
            if i % 3 == 2 { memory.free(all.remove(at: i % all.count).0) }
        }
        let right = all.count { a, i in memory[a].load(at: Int(i) * 97, as: UInt64.self) == i }
        #expect(right == all.count)
        #expect(Set(all.map { $0.0 }).count == all.count)
    }
    @Test("Nothing is lost when all count") func counting() async throws {
        let memory = SharedMemory(), a = try #require(memory.allocate(byteCount: 16))
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<8 { g.addTask { for i in 0..<10_000 { memory[a].update(.add, UInt32(i & 1), at: 4, ordering: .relaxed); memory[a].update(.unsignedMax, UInt64(i), at: 8, ordering: .relaxed) } } }
        }
        let count = memory[a].load(at: 4, as: UInt32.self), most = memory[a].load(at: 8, as: UInt64.self), torn = memory[a].update(.add, 1 as UInt32, at: 6, ordering: .relaxed)
        #expect(count == 40_000 && most == 9_999 && torn == nil)
        let first = memory[a].compareExchange(expected: 5 as UInt32, desired: 6, at: 4, ordering: .relaxed)
        #expect(first?.exchanged == false && first?.original == 40_000)
    }
    @Test("A file is memory, and stays as it is") func files() throws {
        let memory = SharedMemory(), a = try #require(memory.map(file: #filePath))
        func first(_ address: UInt64) -> UInt8 { memory[address].load() }
        #expect(first(a) == 0x69)
        let count = memory[a].withBytes(6) { bytes in bytes.storeBytes(of: 0, toByteOffset: 0, as: UInt8.self); return bytes.byteCount }
        #expect(count == 6)
        let b = try #require(memory.map(file: #filePath))
        #expect(first(b) == 0x69 && first(a) == 0)
        #expect(memory.map(file: "/nothing/here") == nil)
        let tooMuch: Void? = memory[b].withBytes(1 << 30) { _ in }
        #expect(tooMuch == nil)
    }
    @Test("Bytes go in and out at once, or not at all") func copies() throws {
        let memory = SharedMemory(), a = try #require(memory.allocate(byteCount: 16)), bytes: [UInt8] = (0..<12).map { UInt8($0 + 1) }
        let isIn = memory[a + 4].write(bytes.span.bytes), isTooMuch = memory[a + 5].write(bytes.span.bytes), isNowhere = memory[a + 17].write(bytes.span.bytes)
        #expect(isIn && !isTooMuch && !isNowhere)
        var all = [UInt8](repeating: 9, count: 16), few = [UInt8](repeating: 9, count: 20)
        func read(_ to: inout [UInt8]) -> Bool { var s = to.mutableSpan, b = s.mutableBytes; return memory[a].read(into: &b) }
        #expect(read(&all) && all == [0, 0, 0, 0] + bytes)
        #expect(!read(&few) && few.allSatisfy { $0 == 9 })
        let sum = memory[a + 4].withSpan(12) { b in b.byteOffsets.reduce(0) { $0 + Int(b.load(fromByteOffset: $1, as: UInt8.self)) } }, none = memory[a + 4].withSpan(13) { $0.byteCount }, nothing = memory[a + 16].withSpan(0) { $0.byteCount }
        #expect(sum == 78 && none == nil && nothing == 0)
    }
}
