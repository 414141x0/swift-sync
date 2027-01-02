# swift-sync

What threads share, for Apple's processors: everything that the standard library's `Synchronization` has, and what it takes to be much faster than one lock for all. Works in Embedded Swift, allocates nothing, and depends on nothing.

```swift
import Sync

// Changed by many: each core has its own, and they are put together when somebody asks.
let hits = PerCore<Int> { 0 }
hits.withLocal { $0 += 1 }
print(hits.sum)

// Read by many, changed now and then. Any type.
let routes = RWLock<[String: Int]>([:])
let port = routes.withReadLock { $0["home"] }
routes.withWriteLock { $0["home"] = 8080 }

// The same for small plain values. Readers write nothing at all.
struct Timing: BitwiseCopyable, Sendable { var start, rate: Double }
let clock = SeqLock(Timing(start: 0, rate: 1))
clock.update { $0.rate = 2 }
let now = clock.read()

// Made once, by whoever needs it first, and stored in place.
let table = OnceCell<[UInt32]>()
let row = table.getOrInitialize { makeTable() }[7]
```

## Which one?

Start with `Mutex`. When threads get in each other's way, ask what they share:

| | For | Costs |
|---|---|---|
| `Mutex` | Everything. Whoever waits lends its priority to the thread that has the lock | One thread at a time |
| `PerCore` | What many threads change and few ask for as a whole: counters, statistics, spare buffers, caches | 4.5 KB and more. Which value a thread gets is not certain |
| `RWLock` | What many threads read and few change | The first change after a read takes about 0.1 µs more |
| `SeqLock` | The same for small plain values | Reads may have to be done again while somebody writes |
| `OnceCell` | What is made at most once | If what makes it asks for it, that waits for ever |
| `Portions` | Memory that several threads change at once, each a part of its own | Give each thread as much as is worth some microseconds |
| `SharedMemory` | Memory that any thread reads and changes anywhere, by address, as shaders do | Only single numbers are safe, and the order is yours to keep |
| `FastMutex` | Two or three threads of the same priority that hold the lock for a moment | Nobody lends anybody priority. Never share one between the main thread and work in the background |
| `Atomic` | A single value of up to 128 bits | When many threads change it all the time, it wanders from core to core |

`PerCore` has two ways in: `withLocal` for short work, and `withFirstFree` for values that get better with use, like a cache. With that, a thread alone always gets the same one.

They are made of smaller parts that you can use as well: `CacheAligned` keeps a value on lines of memory of its own, `Atomic.wait(whileEqualTo:)` puts a thread to sleep until a value changes, `Locked` puts a value behind any `RawLock`, and `Mutex` is no more than `Locked<UnfairLock, Value>`.

## How fast?

No lock is much faster than the system's, and an atomic instruction is the same one everywhere. What takes time is that cores wait for each other's memory. So the fast ones here are those where they don't share any. Nanoseconds for each call on an M4 Pro, all threads together, from `swift run -c release SyncBench`:

| Threads | 1 | 2 | 4 | 8 | 12 |
|---|--:|--:|--:|--:|--:|
| **Count something**: `Synchronization.Atomic` | 1.6 | 3.8 | 7.1 | 17 | 9.8 |
| `Synchronization.Mutex` | 1.7 | 11 | 6.6 | 5.0 | 5.0 |
| `PerCore` | 1.5 | 0.8 | 0.4 | 0.2 | 0.3 |
| **Read 32 bytes**: `Synchronization.Mutex` | 1.8 | 8.6 | 7.7 | 5.6 | 5.1 |
| `RWLock` | 1.2 | 0.6 | 0.3 | 0.2 | 0.2 |
| `SeqLock` | 0.6 | 0.3 | 0.2 | 0.1 | 0.1 |
| **Look something up in a dictionary**: `Synchronization.Mutex` | 7.6 | 26 | 20 | 18 | 19 |
| `RWLock` | 6.4 | 3.2 | 1.6 | 0.8 | 0.9 |
| **The same, and 1 call in 1,000 changes it**: `Synchronization.Mutex` | 7.9 | 29 | 19 | 19 | 19 |
| `RWLock` | 6.9 | 3.7 | 2.1 | 2.4 | 3.1 |
| **Read what was made once**: `Synchronization.Mutex` | 1.8 | 8.0 | 7.5 | 5.3 | 5.3 |
| `OnceCell` | 0.24 | 0.13 | 0.07 | 0.06 | 0.04 |
| **Take a spare buffer and put it back**: `Synchronization.Mutex` | 4.8 | 51 | 25 | 17 | 17 |
| `PerCore` | 3.8 | 1.9 | 1.0 | 0.8 | 0.8 |
| **Change one value that all need**: `Synchronization.Mutex` | 28 | 70 | 50 | 52 | 55 |
| `Mutex` | 28 | 72 | 54 | 51 | 54 |
| `FastMutex` | 29 | 30 | 45 | 54 | 53 |

The last three rows are the ones to remember: if all threads really need the same value, nothing here helps.

What one notices more than the average is the unlucky call. With 8 threads, 1 call in 100 and 1 in 1,000 takes at least this long, measured with a clock that goes in steps of 42 ns:

| | 1 in 100 | 1 in 1,000 |
|---|--:|--:|
| `Synchronization.Mutex` | 9,000 ns | 20,000 ns and more |
| `Synchronization.Atomic` | 800 ns | 1,000 ns |
| `PerCore`, `RWLock` for reading, `SeqLock` | 42 ns | 84 ns |

## Instead of `Synchronization`

Change the import, and the rest stays as it is: `Atomic` with all its types and operations, `Mutex`, `AtomicLazyReference`, `WordPair`, `Disconnected`. The standard library's own tests say so; `zsh Tools/standard-tests.sh <a checkout of swiftlang/swift>` runs them unchanged against this package. In addition there are:

- 128-bit integers, `Atomic.update(ordering:_:)` for changes that aren't a single instruction, and waiting for a change.
- `Atomic<Value>` in generic code. All operations are there for every `AtomicRepresentable`.
- A `Mutex` of 4 bytes instead of 64 in Embedded Swift.

A file that imports both has to say which `Atomic` it means.

## Add it

```swift
.package(url: "https://github.com/414141x0/swift-sync.git", .upToNextMinor(from: "0.2.2"))
```

and `.product(name: "Sync", package: "swift-sync")` to the target. Needs Swift 6.4, and macOS or iOS 27 on a 64-bit processor.

## Good to know

Storage that stays in one place and is shared by threads is what the standard library itself has to make by hand, so this package says `unsafe` where it does the same, and needs five experimental features of the compiler. Packages that use it need none of that.

Two things to avoid: a thread that reads under an `RWLock` can't take the same lock again, not even to read, and a writer can't lend its priority to the readers it waits for, so don't read for long in the background what the main thread changes.

`zsh Tools/audit.sh` compiles everything as Embedded Swift for macOS and iOS, the C part with bounds safety and all warnings as errors, and runs a program that needs nothing but `libSystem`. The tests also pass with the thread sanitizer.
