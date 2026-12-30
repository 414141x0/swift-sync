// SyncBench/main.swift
// Head-to-head Apple Silicon benchmark: `Sync` vs Swift stdlib `Synchronization`.

import Sync
import Synchronization

@inline(__always)
func mix(_ x: UInt64, iters: Int) -> UInt64 {
    var v = x
    for _ in 0..<iters {
        v ^= v &<< 13
        v ^= v &>> 7
        v ^= v &<< 17
    }
    return v
}

func measureMs(_ body: () async -> Void) async -> Double {
    var best = Double.infinity
    for _ in 0..<3 {
        let d = await ContinuousClock().measure(body)
        let ms = Double(d.components.seconds) * 1e3 + Double(d.components.attoseconds) / 1e15
        if ms < best { best = ms }
    }
    return best
}

func fmt(_ ms: Double) -> String {
    let r = (ms * 100).rounded() / 100
    return "\(r) ms"
}

// 1. Read-mostly benchmark (8 concurrent readers, 32-byte payload): Sync.SeqLock vs Sync.RWLock vs stdlib Mutex
struct FrameClock: BitwiseCopyable, Sendable {
    var a: UInt64
    var b: UInt64
    var c: UInt64
    var d: UInt64
}

func benchReadMostly(readers: Int, opsPerReader: Int) async {
    let stdMutex = Synchronization.Mutex(FrameClock(a: 1, b: 2, c: 3, d: 4))
    let syncMutex = Sync.Mutex(FrameClock(a: 1, b: 2, c: 3, d: 4))
    let syncRW = Sync.RWLock(FrameClock(a: 1, b: 2, c: 3, d: 4))
    let syncSeq = Sync.SeqLock(FrameClock(a: 1, b: 2, c: 3, d: 4))

    let tStd = await measureMs {
        await withTaskGroup(of: UInt64.self) { g in
            for _ in 0..<readers {
                g.addTask {
                    var acc: UInt64 = 0
                    for _ in 0..<opsPerReader {
                        let s = stdMutex.withLock { $0 }
                        acc &+= s.a &+ s.d
                    }
                    return acc
                }
            }
            for await _ in g {}
        }
    }

    let tSyncM = await measureMs {
        await withTaskGroup(of: UInt64.self) { g in
            for _ in 0..<readers {
                g.addTask {
                    var acc: UInt64 = 0
                    for _ in 0..<opsPerReader {
                        let s = syncMutex.withLock { $0 }
                        acc &+= s.a &+ s.d
                    }
                    return acc
                }
            }
            for await _ in g {}
        }
    }

    let tRW = await measureMs {
        await withTaskGroup(of: UInt64.self) { g in
            for _ in 0..<readers {
                g.addTask {
                    var acc: UInt64 = 0
                    for _ in 0..<opsPerReader {
                        let s = syncRW.withReadLock { $0 }
                        acc &+= s.a &+ s.d
                    }
                    return acc
                }
            }
            for await _ in g {}
        }
    }

    let tSeq = await measureMs {
        await withTaskGroup(of: UInt64.self) { g in
            for _ in 0..<readers {
                g.addTask {
                    var acc: UInt64 = 0
                    for _ in 0..<opsPerReader {
                        let s = syncSeq.read()
                        acc &+= s.a &+ s.d
                    }
                    return acc
                }
            }
            for await _ in g {}
        }
    }

    let speedup = ((tStd / max(tSeq, 0.001)) * 10).rounded() / 10
    print("Read-mostly (\(readers) readers x \(opsPerReader) reads, 32B struct):")
    print("  stdlib Synchronization.Mutex : \(fmt(tStd))")
    print("  Sync.Mutex (depth-gated PI)  : \(fmt(tSyncM))")
    print("  Sync.RWLock (12B futex)      : \(fmt(tRW))")
    print("  Sync.SeqLock (zero-write)    : \(fmt(tSeq))  (\(speedup)x faster than stdlib Mutex!)")
}

// 2. Write contention benchmark (2, 4, 8 threads): stdlib Mutex vs Sync.Mutex vs Sync.FastMutex
func benchMutexContention(threads: Int, totalOps: Int, outsideWork: Int) async {
    let per = totalOps / threads
    let stdM = Synchronization.Mutex<UInt64>(0)
    let syncM = Sync.Mutex<UInt64>(0)
    let fastM = Sync.FastMutex<UInt64>(0)

    let tStd = await measureMs {
        await withTaskGroup(of: UInt64.self) { g in
            for tid in 0..<threads {
                g.addTask {
                    var local = UInt64(tid + 1)
                    for _ in 0..<per {
                        local = mix(local, iters: outsideWork)
                        stdM.withLock { $0 = mix($0 ^ local, iters: 4) }
                    }
                    return local
                }
            }
            for await _ in g {}
        }
    }

    let tSync = await measureMs {
        await withTaskGroup(of: UInt64.self) { g in
            for tid in 0..<threads {
                g.addTask {
                    var local = UInt64(tid + 1)
                    for _ in 0..<per {
                        local = mix(local, iters: outsideWork)
                        syncM.withLock { $0 = mix($0 ^ local, iters: 4) }
                    }
                    return local
                }
            }
            for await _ in g {}
        }
    }

    let tFast = await measureMs {
        await withTaskGroup(of: UInt64.self) { g in
            for tid in 0..<threads {
                g.addTask {
                    var local = UInt64(tid + 1)
                    for _ in 0..<per {
                        local = mix(local, iters: outsideWork)
                        fastM.withLock { $0 = mix($0 ^ local, iters: 4) }
                    }
                    return local
                }
            }
            for await _ in g {}
        }
    }

    print("Contended write (\(threads) thr, \(totalOps) ops, outside=\(outsideWork)): stdlib=\(fmt(tStd)) | Sync.Mutex=\(fmt(tSync)) | Sync.FastMutex=\(fmt(tFast))")
}

// 3. Lazy read benchmark (8 threads x 2M reads): Sync.OnceCell vs stdlib Mutex<Int?>
func benchOnceCell(threads: Int, opsPerThread: Int) async {
    let stdM = Synchronization.Mutex<Int?>(nil)
    let cell = Sync.OnceCell<Int>()

    let tStd = await measureMs {
        await withTaskGroup(of: Int.self) { g in
            for _ in 0..<threads {
                g.addTask {
                    var s = 0
                    for _ in 0..<opsPerThread {
                        s &+= stdM.withLock {
                            if $0 == nil { $0 = 42 }
                            return $0!
                        }
                    }
                    return s
                }
            }
            for await _ in g {}
        }
    }

    let tCell = await measureMs {
        await withTaskGroup(of: Int.self) { g in
            for _ in 0..<threads {
                g.addTask {
                    var s = 0
                    for _ in 0..<opsPerThread {
                        s &+= cell.getOrInitialize { 42 }
                    }
                    return s
                }
            }
            for await _ in g {}
        }
    }

    let speedup = ((tStd / max(tCell, 0.001)) * 10).rounded() / 10
    print("Lazy init read (\(threads) thr x \(opsPerThread) reads): stdlib Mutex=\(fmt(tStd)) | Sync.OnceCell=\(fmt(tCell)) (\(speedup)x faster!)")
}

print("=== swift-sync vs Swift stdlib Synchronization (Apple Silicon) ===")
await benchReadMostly(readers: 8, opsPerReader: 500_000)
await benchOnceCell(threads: 8, opsPerThread: 500_000)
for t in [1, 2, 4, 8] {
    await benchMutexContention(threads: t, totalOps: 400_000, outsideWork: 20)
}
