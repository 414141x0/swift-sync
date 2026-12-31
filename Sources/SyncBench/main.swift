// What the standard library's `Synchronization` and this package need for the same work, with 1 to 12 threads that start together.
// `swift run -c release SyncBench`

import Foundation
import Sync
import Synchronization

typealias StandardAtomic = Synchronization.Atomic
typealias StandardMutex = Synchronization.Mutex

let threadCounts = [1, 2, 4, 8, 12]

/// Nanoseconds for each call, over all threads: the best of five runs in which each thread does `count` of them.
func nanoseconds(threads: Int, count: Int, _ work: @escaping @Sendable (_ thread: Int, _ count: Int) -> Void) -> Double {
    var best = Double.infinity
    for _ in 0..<5 {
        let shared = Shared(threads: threads, work: work)
        for index in 0..<threads {
            let thread = Thread {
                shared.ready.wrappingAdd(1, ordering: .acquiringAndReleasing)
                while !shared.start.load(ordering: .acquiring) {}
                shared.work(index, count)
                if shared.left.wrappingSubtract(1, ordering: .acquiringAndReleasing).newValue == 0 { shared.left.wakeAll() }
            }
            thread.qualityOfService = .userInteractive
            thread.start()
        }
        while shared.ready.load(ordering: .acquiring) < threads {}
        let begin = DispatchTime.now().uptimeNanoseconds
        shared.start.store(true, ordering: .releasing)
        while true {
            let now = shared.left.load(ordering: .acquiring)
            if now == 0 { break }
            shared.left.wait(whileEqualTo: now)
        }
        best = min(best, Double(DispatchTime.now().uptimeNanoseconds - begin) / Double(count * threads))
    }
    return best
}

final class Shared: Sendable {
    let ready = Sync.Atomic(0), start = Sync.Atomic(false), left: Sync.Atomic<UInt32>
    let work: @Sendable (Int, Int) -> Void
    init(threads: Int, work: @escaping @Sendable (Int, Int) -> Void) {
        left = Sync.Atomic(UInt32(threads))
        self.work = work
    }
}

func column(_ value: Double) -> String {
    let text = String((value * 100).rounded() / 100)
    return String(repeating: " ", count: max(1, 9 - text.count)) + text
}

func title(_ text: String) {
    print("\n\(text)\n" + "".padding(toLength: 44, withPad: " ", startingAt: 0) + threadCounts.map { String(repeating: " ", count: $0 > 9 ? 7 : 8) + String($0) }.joined())
}

func row(_ name: String, count: Int = 400_000, _ work: @escaping @Sendable (Int, Int) -> Void) {
    let times = threadCounts.map { nanoseconds(threads: $0, count: count, work) }
    print(name.padding(toLength: 44, withPad: " ", startingAt: 0) + times.map(column).joined())
}

struct Timing: BitwiseCopyable, Sendable { var a, b, c, d: UInt64 }

/// Something that the compiler can't leave out.
let sink = Sync.PerCore<UInt64> { 0 }
@Sendable func keep(_ total: UInt64) { sink.withLocal { $0 &+= total } }

@inline(__always) func mix(_ value: UInt64, _ times: Int) -> UInt64 {
    var value = value
    for _ in 0..<times { value ^= value &<< 13; value ^= value &>> 7; value ^= value &<< 17 }
    return value
}

final class Counters: Sendable {
    let standardAtomic = StandardAtomic<Int>(0), standardMutex = StandardMutex<Int>(0)
    let atomic = Sync.Atomic<Int>(0), perCore = Sync.PerCore<Int> { 0 }
}

func counting() {
    let counters = Counters()
    title("Count something (ns per call; threads across)")
    row("Synchronization.Atomic, wrappingAdd") { _, count in for _ in 0..<count { counters.standardAtomic.wrappingAdd(1, ordering: .relaxed) } }
    row("Synchronization.Mutex, += 1") { _, count in for _ in 0..<count { counters.standardMutex.withLock { $0 += 1 } } }
    row("Atomic, wrappingAdd") { _, count in for _ in 0..<count { counters.atomic.wrappingAdd(1, ordering: .relaxed) } }
    row("PerCore, += 1") { _, count in for _ in 0..<count { counters.perCore.withLocal { $0 += 1 } } }
    precondition(counters.perCore.sum == 5 * 400_000 * threadCounts.reduce(0, +))
}

final class Values: Sendable {
    static let timing = Timing(a: 1, b: 2, c: 3, d: 4)
    static let names = Dictionary(uniqueKeysWithValues: (0..<100).map { ($0, $0 * 3) })
    let standard = StandardMutex(timing), mutex = Sync.Mutex(timing), rw = Sync.RWLock(timing), seq = Sync.SeqLock(timing)
    let standardNames = StandardMutex(names), namesRW = Sync.RWLock(names)
    let standardOnce = StandardMutex<Int?>(nil), once = Sync.OnceCell<Int>()
}

func reading() {
    let values = Values()
    title("Read 32 bytes")
    row("Synchronization.Mutex") { _, count in var t: UInt64 = 0; for _ in 0..<count { let v = values.standard.withLock { $0 }; t &+= v.a ^ v.d }; keep(t) }
    row("Mutex") { _, count in var t: UInt64 = 0; for _ in 0..<count { let v = values.mutex.withLock { $0 }; t &+= v.a ^ v.d }; keep(t) }
    row("RWLock") { _, count in var t: UInt64 = 0; for _ in 0..<count { let v = values.rw.withReadLock { $0 }; t &+= v.a ^ v.d }; keep(t) }
    row("SeqLock") { _, count in var t: UInt64 = 0; for _ in 0..<count { let v = values.seq.read(); t &+= v.a ^ v.d }; keep(t) }

    title("Look something up in a dictionary")
    row("Synchronization.Mutex") { _, count in var t = 0; for i in 0..<count { t &+= values.standardNames.withLock { $0[i % 100]! } }; keep(UInt64(t)) }
    row("RWLock") { _, count in var t = 0; for i in 0..<count { t &+= values.namesRW.withReadLock { $0[i % 100]! } }; keep(UInt64(t)) }

    title("The same, and one call in 1,000 changes it")
    row("Synchronization.Mutex") { _, count in
        var t = 0
        for i in 0..<count { if i % 1000 == 0 { values.standardNames.withLock { $0[7]! += 1 } } else { t &+= values.standardNames.withLock { $0[i % 100]! } } }
        keep(UInt64(t))
    }
    row("RWLock") { _, count in
        var t = 0
        for i in 0..<count { if i % 1000 == 0 { values.namesRW.withWriteLock { $0[7]! += 1 } } else { t &+= values.namesRW.withReadLock { $0[i % 100]! } } }
        keep(UInt64(t))
    }

    title("Read what was made once")
    row("Synchronization.Mutex") { _, count in
        var t = 0
        for _ in 0..<count { t &+= values.standardOnce.withLock { if $0 == nil { $0 = 42 }; return $0! } }
        keep(UInt64(t))
    }
    row("OnceCell") { _, count in var t = 0; for _ in 0..<count { t &+= values.once.getOrInitialize { 42 } }; keep(UInt64(t)) }
}

final class Lists: Sendable {
    let standard = StandardMutex<[Int]>(Array(0..<64)), perCore = Sync.PerCore<[Int]> { Array(0..<8) }
}

func reusing() {
    let lists = Lists()
    title("Take a buffer from a list of spare ones and put it back")
    row("Synchronization.Mutex") { _, count in
        for _ in 0..<count { let one = lists.standard.withLock { $0.popLast() } ?? 0; lists.standard.withLock { $0.append(one) } }
    }
    row("PerCore") { _, count in
        for _ in 0..<count { let one = lists.perCore.withLocal { $0.popLast() } ?? 0; lists.perCore.withLocal { $0.append(one) } }
    }
}

final class Locks: Sendable {
    let standard = StandardMutex<UInt64>(1), mutex = Sync.Mutex<UInt64>(1), fast = Sync.FastMutex<UInt64>(1), rw = Sync.RWLock<UInt64>(1)
}

func changing() {
    let locks = Locks()
    title("Change one value under a lock, with a little work in between")
    row("Synchronization.Mutex", count: 100_000) { t, count in var x = UInt64(t + 1); for _ in 0..<count { x = mix(x, 20); locks.standard.withLock { $0 = mix($0 ^ x, 4) } } }
    row("Mutex", count: 100_000) { t, count in var x = UInt64(t + 1); for _ in 0..<count { x = mix(x, 20); locks.mutex.withLock { $0 = mix($0 ^ x, 4) } } }
    row("FastMutex", count: 100_000) { t, count in var x = UInt64(t + 1); for _ in 0..<count { x = mix(x, 20); locks.fast.withLock { $0 = mix($0 ^ x, 4) } } }
    row("RWLock, writing", count: 100_000) { t, count in var x = UInt64(t + 1); for _ in 0..<count { x = mix(x, 20); locks.rw.withWriteLock { $0 = mix($0 ^ x, 4) } } }
}

/// How long the unlucky calls take: with a clock around each, so in steps of 42 ns.
func waiting() {
    let counters = Counters(), values = Values()
    print("\n8 threads: how long 1 call in 100, in 1,000 and in 10,000 takes at least (ns)")
    func row(_ name: String, _ work: @escaping @Sendable () -> Void) {
        let all = Times()
        _ = nanoseconds(threads: 8, count: 100_000) { _, count in
            var times: [UInt64] = []
            times.reserveCapacity(count)
            for _ in 0..<count {
                let begin = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                work()
                times.append(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - begin)
            }
            let done = times
            all.times.withLock { $0 += done }
        }
        let times = all.times.withLock { $0.sorted() }
        print(name.padding(toLength: 44, withPad: " ", startingAt: 0) + [100, 1_000, 10_000].map { column(Double(times[times.count - times.count / $0])) }.joined())
    }
    row("Synchronization.Mutex, += 1") { counters.standardMutex.withLock { $0 += 1 } }
    row("Synchronization.Atomic, wrappingAdd") { counters.standardAtomic.wrappingAdd(1, ordering: .relaxed) }
    row("PerCore, += 1") { counters.perCore.withLocal { $0 += 1 } }
    row("Synchronization.Mutex, reading") { keep(values.standard.withLock { $0 }.a) }
    row("RWLock, reading") { keep(values.rw.withReadLock { $0 }.a) }
    row("SeqLock") { keep(values.seq.read().a) }
}

final class Times: Sendable { let times = Sync.Mutex<[UInt64]>([]) }

counting()
reading()
reusing()
changing()
waiting()
print("\n(\(sink.sum & 1))")
