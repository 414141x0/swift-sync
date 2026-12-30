// SyncTests/SyncTests.swift
// Comprehensive correctness, concurrency stress, memory-ordering, and layout tests for `Sync`.

import Sync
import Testing

@Suite(.serialized) struct SyncTests {
    @Test func `atomic integers, word pairs, bools, floats, and LSE operations`() {
        let a = Atomic<Int>(10)
        #expect(a.wrappingAdd(5, ordering: .acquiringAndReleasing) == (10, 15))
        #expect(a.wrappingSubtract(3, ordering: .acquiringAndReleasing) == (15, 12))
        #expect(a.bitwiseOr(0x100, ordering: .relaxed) == (12, 0x10C))
        #expect(a.bitwiseAnd(0x0FF, ordering: .relaxed) == (0x10C, 12))
        #expect(a.bitwiseXor(0x00F, ordering: .relaxed) == (12, 3))
        #expect(a.min(1, ordering: .relaxed) == (3, 1))
        #expect(a.max(99, ordering: .relaxed) == (1, 99))
        #expect(a.add(1, ordering: .relaxed) == (99, 100))
        #expect(a.subtract(10, ordering: .relaxed) == (100, 90))

        let flag = Atomic<Bool>(false)
        #expect(flag.logicalOr(true, ordering: .acquiringAndReleasing) == (false, true))
        #expect(flag.logicalXor(true, ordering: .relaxed) == (true, false))
        #expect(flag.logicalAnd(true, ordering: .relaxed) == (false, false))

        let f = Atomic<Double>(3.5)
        #expect(f.exchange(7.25, ordering: .acquiringAndReleasing) == 3.5)
        #expect(f.load(ordering: .acquiring) == 7.25)

        // 128-bit WordPair (ARMv8.4 LSE2 ldp/stp + ARMv8.1 caspal)
        let pair = Atomic<WordPair>(WordPair(first: 1, second: 2))
        let cas1 = pair.compareExchange(
            expected: WordPair(first: 1, second: 2),
            desired: WordPair(first: 100, second: 200),
            ordering: .acquiringAndReleasing
        )
        #expect(cas1.exchanged && cas1.original == WordPair(first: 1, second: 2))
        #expect(pair.load(ordering: .acquiring) == WordPair(first: 100, second: 200))
    }

    @Test func `compact inline memory layouts and 128-byte Apple Silicon cache alignment`() {
        #expect(MemoryLayout<Mutex<Int>>.size == 16)       // 8B lock header + 8B Int (vs 72B Embedded stdlib!)
        #expect(MemoryLayout<FastMutex<Int>>.size == 16)   // 8B futex header + 8B Int
        #expect(MemoryLayout<RWLock<Int>>.size <= 24)      // 12B header + padding + 8B Int (vs 200B pthread_rwlock_t!)
        #expect(MemoryLayout<CacheAligned<Atomic<Int>>>.stride >= HardwareSync.cacheLineSize)
    }

    @Test func `mutex and fast mutex multi-threaded stress and noncopyable state`() async {
        struct UniqueBox: ~Copyable { var sum: Int = 0 }
        let m = Mutex(UniqueBox())
        let fm = FastMutex(UniqueBox())

        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<8 {
                g.addTask {
                    for _ in 0..<10_000 {
                        m.withLock { $0.sum &+= 1 }
                        fm.withLock { $0.sum &+= 1 }
                    }
                }
            }
        }
        #expect(m.withLock { $0.sum } == 80_000)
        #expect(fm.withLock { $0.sum } == 80_000)

        // withLockIfAvailable returns nil on re-entry without deadlocking
        let nested = m.withLock { _ -> Bool in
            m.withLockIfAvailable { _ in true } == nil
        }
        #expect(nested)
    }

    @Test func `seqlock lock-free concurrent reads see strictly consistent snapshots`() async {
        struct Snapshot: BitwiseCopyable, Sendable {
            var a: UInt64
            var b: UInt64
            var c: UInt64
            var checksum: UInt64
        }

        let seq = SeqLock(Snapshot(a: 0, b: 0, c: 0, checksum: 0))
        let done = Atomic<Bool>(false)
        let inconsistent = Atomic<Int>(0)
        let totalReads = Atomic<Int>(0)

        await withTaskGroup(of: Void.self) { g in
            // 1 writer publishing correlated 32-byte snapshots
            g.addTask {
                for i in UInt64(1)...50_000 {
                    let s = Snapshot(a: i, b: i &* 3, c: i ^ 0xDEAD_BEEF, checksum: i &+ (i &* 3) &+ (i ^ 0xDEAD_BEEF))
                    seq.write(s)
                }
                done.store(true, ordering: .releasing)
            }
            // 6 concurrent readers checking every snapshot for torn reads
            for _ in 0..<6 {
                g.addTask {
                    var reads = 0
                    while !done.load(ordering: .acquiring) {
                        let s = seq.read()
                        if s.checksum != (s.a &+ s.b &+ s.c) {
                            inconsistent.wrappingAdd(1, ordering: .relaxed)
                        }
                        reads &+= 1
                    }
                    totalReads.wrappingAdd(reads, ordering: .relaxed)
                }
            }
        }
        #expect(inconsistent.load(ordering: .relaxed) == 0)
        #expect(totalReads.load(ordering: .relaxed) > 0)
        let final = seq.read()
        #expect(final.a == 50_000 && final.checksum == final.a &+ final.b &+ final.c)
    }

    @Test func `rwlock concurrent readers and writer exclusion under contention`() async {
        let rw = RWLock((a: 0, b: 0))
        let badReads = Atomic<Int>(0)

        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<2 {
                g.addTask {
                    for _ in 0..<5_000 {
                        rw.withWriteLock { s in
                            s.a &+= 1
                            s.b &+= 1
                        }
                    }
                }
            }
            for _ in 0..<6 {
                g.addTask {
                    for _ in 0..<10_000 {
                        let ok = rw.withReadLock { $0.a == $0.b }
                        if !ok { badReads.wrappingAdd(1, ordering: .relaxed) }
                    }
                }
            }
        }
        #expect(badReads.load(ordering: .relaxed) == 0)
        let final = rw.withReadLock { $0 }
        #expect(final.a == 10_000 && final.b == 10_000)
    }

    @Test func `once cell initializes exactly once and recovers on thrown error`() async {
        struct InitErr: Error {}
        let cell = OnceCell<Int>()
        let attempts = Atomic<Int>(0)

        // First initializer throws -> cell stays empty and allows retry
        do {
            _ = try cell.getOrInitialize { () throws(InitErr) -> Int in
                attempts.wrappingAdd(1, ordering: .relaxed)
                throw InitErr()
            }
            Issue.record("Expected thrown InitErr")
        } catch {}
        #expect(!cell.isInitialized && attempts.load(ordering: .relaxed) == 1)

        // 8 concurrent threads race to initialize -> factory executes exactly once
        let results = Mutex<[Int]>([])
        await withTaskGroup(of: Void.self) { g in
            for i in 0..<8 {
                g.addTask {
                    let v = cell.getOrInitialize {
                        attempts.wrappingAdd(1, ordering: .relaxed)
                        return 42 + i - i
                    }
                    results.withLock { $0.append(v) }
                }
            }
        }
        let ready = cell.isInitialized
        #expect(ready)
        #expect(attempts.load(ordering: .relaxed) == 2)
        #expect(results.withLock { $0 } == Array(repeating: 42, count: 8))
    }

    @Test func `atomic wait and wake and timeout work accurately`() async {
        let gate = Atomic<UInt32>(0)
        // Timeout returns false when unchanged
        let timedOut = !gate.wait(whileEqualTo: 0, timeoutNanoseconds: 2_000_000)
        #expect(timedOut)

        let woken = Atomic<Int>(0)
        await withTaskGroup(of: Void.self) { g in
            for _ in 0..<4 {
                g.addTask {
                    while gate.load(ordering: .acquiring) == 0 {
                        _ = gate.wait(whileEqualTo: 0)
                    }
                    woken.wrappingAdd(1, ordering: .relaxed)
                }
            }
            g.addTask {
                try? await Task.sleep(nanoseconds: 5_000_000)
                gate.store(1, ordering: .releasing)
                gate.wakeAll()
            }
        }
        #expect(woken.load(ordering: .relaxed) == 4)
    }

    @Test func `atomic lazy reference and disconnected region transfer`() {
        final class Token: Sendable { let id: Int; init(_ id: Int) { self.id = id } }
        let lazyRef = AtomicLazyReference<Token>()
        #expect(lazyRef.load() == nil)
        let a = lazyRef.storeIfNil(Token(7))
        let b = lazyRef.storeIfNil(Token(99))
        #expect(a === b && a.id == 7)

        struct NonCopy: ~Copyable { var x: Int }
        var carrier = Disconnected(NonCopy(x: 10))
        let doubled = carrier.withValue { v -> Int in
            v.x *= 2
            return v.x
        }
        #expect(doubled == 20)
        let old = carrier.exchange(newValue: NonCopy(x: 99))
        #expect(old.x == 20)
        #expect(carrier.consume().x == 99)
    }
}
