import Foundation
import Sync
import Testing

/// Runs `body` on as many threads of their own, more than there are cores if need be, and of two priorities, so that some are interrupted anywhere.
func threads(_ count: Int, _ body: @escaping @Sendable (Int) -> Void) async {
    await withTaskGroup(of: Void.self) { group in
        for index in 0..<count {
            group.addTask {
                await withCheckedContinuation { done in
                    let thread = Thread { body(index); done.resume() }
                    thread.qualityOfService = index % 2 == 0 ? .userInitiated : .utility
                    thread.start()
                }
            }
        }
    }
}

/// Two numbers that are the same whenever nobody is in the middle of changing them.
private struct Twins: ~Copyable, Sendable {
    var a = 0, gap = InlineArray<20, Int>(repeating: 0), b = 0
    mutating func change() { a += 1; b += 1 }
}

private final class Behind<Lock: RawLock & ~Copyable & Sendable>: Sendable {
    let value = Locked<Lock, Twins>(Twins()), torn = Atomic(0), skipped = Atomic(0)
}

@Suite(.serialized) struct LockTests {
    private func check<Lock: RawLock & ~Copyable & Sendable>(_: Lock.Type) async {
        let shared = Behind<Lock>()
        await threads(24) { _ in
            for step in 0..<4_000 {
                if step % 4 == 0 {
                    if shared.value.withLockIfAvailable({ $0.change() }) == nil { shared.skipped.wrappingAdd(1, ordering: .relaxed) }
                } else {
                    shared.value.withLock { if $0.a != $0.b { shared.torn.wrappingAdd(1, ordering: .relaxed) }; $0.change() }
                }
            }
        }
        #expect(shared.torn.load(ordering: .relaxed) == 0)
        #expect(shared.value.withLock { $0.a } == 24 * 4_000 - shared.skipped.load(ordering: .relaxed))
    }

    @Test func `one thread at a time`() async {
        await check(UnfairLock.self)
        await check(FastLock.self)
    }

    @Test func sizes() {
        #expect(MemoryLayout<Mutex<Int32>>.size == 8 && MemoryLayout<FastMutex<Int>>.size == 16 && MemoryLayout<RWLock<Int>>.size == 24)
        #expect(MemoryLayout<CacheAligned<Atomic<Int>>>.size == 264)
        #expect(MemoryLayout<PerCore<Int>>.size == 128 + 32 * 144)
    }

    @Test func `given back on every way out`() {
        let list = Mutex([1, 9])
        #expect(throws: CancellationError.self) { try list.withLock { $0.removeLast(); throw CancellationError() } }
        #expect(list.withLockIfAvailable { $0 } == [1])
        #expect(list.withLock { _ in list.withLockIfAvailable { _ in } == nil })
    }

    @Test func `readers and writers`() async {
        final class Shared: Sendable { let value = RWLock(Twins()), torn = Atomic(0), writes = Atomic(0), together = Atomic(0), most = Atomic(0) }
        let shared = Shared()
        await threads(24) { index in
            for step in 0..<6_000 {
                switch (index + step) % 20 {
                case 0: shared.value.withWriteLock { $0.change() }; shared.writes.wrappingAdd(1, ordering: .relaxed)
                case 1: if shared.value.withWriteLockIfAvailable({ $0.change() }) != nil { shared.writes.wrappingAdd(1, ordering: .relaxed) }
                case 2: if shared.value.withReadLockIfAvailable({ $0.a == $0.b }) == false { shared.torn.wrappingAdd(1, ordering: .relaxed) }
                default:
                    shared.value.withReadLock {
                        shared.most.max(shared.together.wrappingAdd(1, ordering: .relaxed).newValue, ordering: .relaxed)
                        if $0.a != $0.b { shared.torn.wrappingAdd(1, ordering: .relaxed) }
                        shared.together.wrappingSubtract(1, ordering: .relaxed)
                    }
                }
            }
        }
        #expect(shared.torn.load(ordering: .relaxed) == 0)
        #expect(shared.value.withReadLock { $0.a } == shared.writes.load(ordering: .relaxed))
        #expect(shared.most.load(ordering: .relaxed) > 1)
    }

    /// The writer goes to sleep, as the readers stay for longer than it looks. If one of them forgot to wake it, this would never end.
    @Test(.timeLimit(.minutes(1))) func `a writer that sleeps is woken`() async {
        final class Shared: Sendable { let locks = InlineArray<3, RWLock<Int>> { _ in RWLock(0) } }
        let shared = Shared()
        await threads(15) { index in
            for step in 0..<150 {
                let lock = (index + step) % 3
                if index < 3 { shared.locks[lock].withWriteLock { $0 += 1 } } else { shared.locks[lock].withReadLock { _ in Thread.sleep(forTimeInterval: 0.0001) } }
            }
        }
        #expect((0..<3).reduce(0) { $0 + shared.locks[$1].withReadLock { $0 } } == 450)
    }

    /// More locks than a core's line has places for, so the last ones have to do without.
    @Test func `reading under many locks at once`() async {
        final class Shared: Sendable { let locks = InlineArray<12, RWLock<Int>> { RWLock($0) } }
        let shared = Shared(), wrong = Atomic(0)
        @Sendable func sum(from index: Int) -> Int { index == 12 ? 0 : shared.locks[index].withReadLock { $0 + sum(from: index + 1) } }
        await threads(16) { index in
            for step in 0..<500 {
                if index == 0 { shared.locks[step % 12].withWriteLock { $0 += 0 } } else if sum(from: 0) != 66 { wrong.wrappingAdd(1, ordering: .relaxed) }
            }
        }
        #expect(wrong.load(ordering: .relaxed) == 0)
    }

    @Test func `a value for each core`() async {
        let counts = PerCore<Int> { 0 }, lists = PerCore<[Int]> { [] }, shared = Atomic(0)
        await threads(40) { index in
            for step in 0..<2_000 {
                counts.withLocal { count in
                    let before = count
                    // Others run on this core now, or this thread goes on on another one, and nobody may have the same value meanwhile.
                    if step % 50 == 0 { Thread.sleep(forTimeInterval: 0.00001) } else if step % 5 == 0 { sched_yield() }
                    if count != before { shared.wrappingAdd(1, ordering: .relaxed) }
                    count = before + 1
                }
                if step < 100 { lists.withLocal { $0.append(index) } }
            }
        }
        #expect(shared.load(ordering: .relaxed) == 0)
        #expect(counts.sum == 80_000)
        var all: [Int] = []
        lists.forEach { all += $0 }
        #expect(all.sorted() == (0..<40).flatMap { Array(repeating: $0, count: 100) })
    }

    @Test func `the first that is free`() async {
        let counts = PerCore<Int> { 0 }, shared = Atomic(0)
        for _ in 0..<100 { counts.withFirstFree { $0 += 1 } }
        var values: [Int] = []
        counts.forEach { values.append($0) }
        #expect(values == [100] + Array(repeating: 0, count: 31))
        await threads(40) { _ in
            for _ in 0..<500 {
                counts.withFirstFree { count in
                    let before = count
                    sched_yield()
                    if count != before { shared.wrappingAdd(1, ordering: .relaxed) }
                    count = before + 1
                }
            }
        }
        #expect(shared.load(ordering: .relaxed) == 0)
        #expect(counts.sum == 20_100)
    }

    @Test func `one value of a core inside another`() {
        let counts = PerCore<Int> { 0 }
        counts.withLocal { outer in counts.withLocal { inner in inner += 1 }; outer += 1 }
        var values: [Int] = []
        counts.forEach { values.append($0) }
        #expect(values.sorted().suffix(3) == [0, 1, 1])
        #expect(throws: CancellationError.self) { try counts.withLocal { _ in throw CancellationError() } }
        #expect(counts.sum == 2)
    }

    struct Snapshot: BitwiseCopyable, Sendable { var a: UInt64, b: UInt32, c: UInt16, d: UInt8; var sum: UInt64 }

    @Test func `a snapshot is of one moment`() async {
        let lock = SeqLock(Snapshot(a: 0, b: 0, c: 0, d: 0, sum: 0)), torn = Atomic(0)
        await threads(16) { index in
            for step in 0..<20_000 {
                if index < 2 {
                    let part = UInt64(step)
                    lock.write(Snapshot(a: part, b: UInt32(part), c: UInt16(truncatingIfNeeded: part), d: UInt8(truncatingIfNeeded: part),
                                        sum: part + part + (part & 0xffff) + (part & 0xff)))
                } else {
                    let now = lock.read()
                    if now.sum != now.a + UInt64(now.b) + UInt64(now.c) + UInt64(now.d) { torn.wrappingAdd(1, ordering: .relaxed) }
                }
            }
        }
        #expect(torn.load(ordering: .relaxed) == 0)
        lock.update { $0.a = 77 }
        #expect(lock.read().a == 77)
    }

    @Test func `made once, and again after a failure`() async {
        let cell = OnceCell<[Int]>(), made = Atomic(0), wrong = Atomic(0)
        #expect(cell.withValueIfInitialized { $0.count } == nil)
        #expect(throws: CancellationError.self) { try cell.getOrInitialize { () throws(CancellationError) in throw CancellationError() } }
        #expect(cell.isInitialized == false)
        await threads(16) { _ in
            let value = cell.getOrInitialize {
                made.wrappingAdd(1, ordering: .relaxed)
                Thread.sleep(forTimeInterval: 0.002)
                return [1, 2, 3]
            }
            if value != [1, 2, 3] { wrong.wrappingAdd(1, ordering: .relaxed) }
        }
        #expect(made.load(ordering: .relaxed) == 1 && wrong.load(ordering: .relaxed) == 0)
    }

    /// Everything that was put somewhere is destroyed once: when it is replaced, and with what holds it.
    @Test func `nothing is kept or destroyed twice`() {
        final class Thing: Sendable {
            let count: Count
            init(_ count: Count) { self.count = count; count.alive.wrappingAdd(1, ordering: .relaxed) }
            deinit { count.alive.wrappingSubtract(1, ordering: .relaxed) }
        }
        final class Count: Sendable { let alive = Atomic(0) }
        let count = Count()
        do {
            let mutex = Mutex(Thing(count)), fast = FastMutex([Thing(count), Thing(count)]), rw = RWLock(Thing(count)), perCore = PerCore { Thing(count) }
            let once = OnceCell<Thing>(), empty = OnceCell<Thing>(), place = AtomicLazyReference<Thing>()
            #expect(count.alive.load(ordering: .relaxed) == 36)
            mutex.withLock { value in value = Thing(count) }
            _ = fast.withLock { $0.removeLast() }
            rw.withWriteLock { $0 = Thing(count) }
            perCore.withLocal { $0 = Thing(count) }
            once.ensureInitialized { Thing(count) }
            _ = once.getOrInitialize { Thing(count) }
            _ = place.storeIfNil(Thing(count))
            _ = place.storeIfNil(Thing(count))
            #expect(empty.isInitialized == false)
            #expect(count.alive.load(ordering: .relaxed) == 37)
        }
        #expect(count.alive.load(ordering: .relaxed) == 0)
    }

    @Test func `a value on its way to another thread`() async {
        final class Box { var value: Int; init(_ value: Int) { self.value = value } }
        var carrier = Disconnected(Box(1))
        #expect(carrier.withValue { $0.value += 1; return $0.value } == 2)
        #expect(carrier.exchange(newValue: Box(5)).value == 2)
        #expect(carrier.consume().value == 5)
    }
}
