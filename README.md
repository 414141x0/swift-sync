# swift-sync

What threads share, for Apple's processors: locks, atomics, and what the standard library's `Synchronization` doesn't have. Works in Embedded Swift; no dependencies.

```swift
import Sync

// Read by many, changed now and then: readers write nothing, so they don't slow each other down.
struct Timing: BitwiseCopyable, Sendable { var start: Double; var rate: Double }
let clock = SeqLock(Timing(start: 0, rate: 1))
clock.write(Timing(start: 2, rate: 1))
let now = clock.read()

// Made once, by whoever needs it first, and stored in place.
let table = OnceCell<[UInt32]>()
let row = table.getOrInitialize { makeTable() }[7]

// Threads that wait for a number to change, without a lock.
let ready = CacheAligned(Atomic<UInt32>(0))
ready.value.wait(whileEqualTo: 0)                 // here
ready.value.store(1, ordering: .releasing)        // and there
ready.value.wakeAll()
```

## Which one?

| | For | Costs |
|---|---|---|
| `SeqLock` | Small plain values that many read and few write | Reads may have to be done again while somebody writes |
| `OnceCell` | Something that is made at most once | If what makes it asks for it, that waits for ever |
| `Mutex` | Everything else. Whoever waits lends its priority to the thread that has the lock | |
| `FastMutex` | A few threads of the same priority that hold the lock for a moment | Nobody lends anybody priority. Never share one between the main thread and work in the background |
| `RWLock` | Reads that take long, a microsecond and more | Each read changes a number that all share, so for short ones `Mutex` is faster |
| `CacheAligned` | A counter or lock that threads change next to one that others read | 256 bytes |
| `Atomic` | Single numbers, pairs of words, and `wait(whileEqualTo:)`, `wakeOne()`, `wakeAll()` on 32 and 64 bits | |

`Atomic` and `Mutex` are meant to be used like those of `Synchronization`, and are about as fast. What they have in addition is that a `Mutex` in Embedded Swift takes 8 bytes instead of 64, and that threads can wait for an `Atomic`.

## How fast?

On an M4 Pro, with `swift run -c release SyncBench`:

| | `Synchronization.Mutex` | Here |
|---|--:|--:|
| 8 threads read 32 bytes 500,000 times each | 21–25 ms | `SeqLock` 0.5 ms, `Mutex` 25–27 ms, `RWLock` 60–190 ms |
| 8 threads read something that was made once | 22 ms | `OnceCell` 0.3 ms |
| 1 thread changes a number 400,000 times | 12 ms | `Mutex` 12 ms, `FastMutex` 12 ms |
| 2 threads | 26–30 ms | `Mutex` 21–23 ms, `FastMutex` 13 ms |
| 4 threads | 24 ms | `Mutex` 23 ms, `FastMutex` 17–19 ms |
| 8 threads | 22 ms | `Mutex` 22 ms, `FastMutex` 22 ms |

## Add it

```swift
.package(url: "https://github.com/414141x0/swift-sync.git", .upToNextMinor(from: "0.1.0"))
```

and `.product(name: "Sync", package: "swift-sync")` to the target. Needs Swift 6.4, and macOS or iOS 27. A file that imports both `Sync` and `Synchronization` has to say which `Atomic` it means.

## Good to know

Storage that stays in one place and is shared by threads is what the standard library itself has to make by hand, so this package says `unsafe` where it does the same, and needs four experimental features of the compiler. Packages that use it need none of that.

`zsh Tools/audit.sh` compiles everything as Embedded Swift for macOS and iOS, the C part with bounds safety and all warnings as errors, and runs a program that needs nothing but `libSystem`.
