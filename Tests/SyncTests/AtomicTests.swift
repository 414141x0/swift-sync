import Foundation
import Sync
import Testing

private let updates: [AtomicUpdateOrdering] = [.relaxed, .acquiring, .releasing, .acquiringAndReleasing, .sequentiallyConsistent]

@Suite struct AtomicTests {
    /// Every operation with every ordering, against what plain arithmetic says.
    private func check<Number: FixedWidthInteger & AtomicRepresentable>(_: Number.Type) {
        var numbers: [Number] = [0, 1, 2, 5, .max, .min, .max - 1, .min + 1]
        for _ in 0..<8 { numbers.append(.random(in: .min ... .max)) }
        for (a, b) in zip(numbers, numbers.shuffled()) {
            for ordering in updates {
                func expect(_ value: Number, _ change: (borrowing Atomic<Number>) -> (oldValue: Number, newValue: Number)) {
                    let atomic = Atomic(a)
                    let result = change(atomic), now = atomic.load(ordering: .sequentiallyConsistent)
                    #expect(result.oldValue == a && result.newValue == value && now == value)
                }
                expect(a &+ b) { $0.wrappingAdd(b, ordering: ordering) }
                expect(a &- b) { $0.wrappingSubtract(b, ordering: ordering) }
                expect(a & b) { $0.bitwiseAnd(b, ordering: ordering) }
                expect(a | b) { $0.bitwiseOr(b, ordering: ordering) }
                expect(a ^ b) { $0.bitwiseXor(b, ordering: ordering) }
                expect(min(a, b)) { $0.min(b, ordering: ordering) }
                expect(max(a, b)) { $0.max(b, ordering: ordering) }
                if !a.addingReportingOverflow(b).overflow { expect(a + b) { $0.add(b, ordering: ordering) } }
                if !a.subtractingReportingOverflow(b).overflow { expect(a - b) { $0.subtract(b, ordering: ordering) } }
            }
        }
    }

    @Test func `integers of every width`() {
        check(Int8.self); check(Int16.self); check(Int32.self); check(Int64.self); check(Int.self); check(Int128.self)
        check(UInt8.self); check(UInt16.self); check(UInt32.self); check(UInt64.self); check(UInt.self); check(UInt128.self)
    }

    /// Load, store and exchange, and that a comparison looks at the whole value.
    private func check<Value: AtomicRepresentable & Equatable>(_ a: Value, _ b: Value) {
        let atomic = Atomic(a)
        let first = atomic.load(ordering: .relaxed), swapped = atomic.exchange(b, ordering: .acquiringAndReleasing), second = atomic.load(ordering: .acquiring)
        #expect(first == a && swapped == a && second == b)
        atomic.store(a, ordering: .releasing)
        let wrong = atomic.compareExchange(expected: b, desired: b, ordering: .sequentiallyConsistent)
        #expect(!wrong.exchanged && wrong.original == a)
        let right = atomic.compareExchange(expected: a, desired: b, successOrdering: .relaxed, failureOrdering: .acquiring)
        #expect(right.exchanged && right.original == a)
        var tries = 0
        while !atomic.weakCompareExchange(expected: b, desired: a, ordering: .releasing).exchanged && tries < 1000 { tries += 1 }
        let last = atomic.load(ordering: .sequentiallyConsistent)
        #expect(last == a)
    }

    enum Light: UInt8, AtomicRepresentable { case red, green }
    struct Name: RawRepresentable, Equatable, AtomicOptionalRepresentable { var rawValue: ObjectIdentifier }
    final class Thing: Sendable {}

    @Test func `everything else that can be atomic`() {
        check(true, false)
        check(Float16(1.5), -.infinity); check(Float(1.5), -0.25); check(Double.pi, .leastNonzeroMagnitude)
        check(WordPair(first: 1, second: 2), WordPair(first: 1, second: .max))
        check(Duration.seconds(3), Duration(attoseconds: -1))
        check(Light.red, .green)
        let one = Thing(), two = Thing()
        check(ObjectIdentifier(one), ObjectIdentifier(two))
        check(Optional(ObjectIdentifier(one)), nil)
        check(Name(rawValue: ObjectIdentifier(one)), Name(rawValue: ObjectIdentifier(two)))
        check(Optional(Name(rawValue: ObjectIdentifier(one))), nil)
    }

    @Test func bool() {
        for a in [false, true] {
            for b in [false, true] {
                let and = Atomic(a), or = Atomic(a), xor = Atomic(a)
                #expect(and.logicalAnd(b, ordering: .relaxed) == (a, a && b))
                #expect(or.logicalOr(b, ordering: .relaxed) == (a, a || b))
                #expect(xor.logicalXor(b, ordering: .relaxed) == (a, a != b))
            }
        }
    }

    /// Generic code can use an atomic of any type, which it can't with the standard library's.
    private func swap<Value: AtomicRepresentable>(_ atomic: borrowing Atomic<Value>, _ value: Value) -> Value { atomic.exchange(value, ordering: .relaxed) }

    @Test func `generic code`() {
        #expect(swap(Atomic(3), 4) == 3)
        #expect(swap(Atomic(true), false) == true)
    }

    @Test func `updates of many threads are all there`() async {
        let wide = Atomic<UInt128>(0), narrow = Atomic<UInt16>(0), pair = Atomic(WordPair(first: 0, second: 0)), decimal = Atomic(0.0)
        await threads(16) { _ in
            for _ in 0..<5_000 {
                wide.wrappingAdd(1 << 64 | 1, ordering: .relaxed)
                narrow.wrappingAdd(1, ordering: .relaxed)
                pair.update(ordering: .relaxed) { $0.first += 1; $0.second += 2 }
                decimal.update(ordering: .relaxed) { $0 += 0.5 }
            }
        }
        let expected: UInt128 = 80_000 << 64 | 80_000
        #expect(wide.load(ordering: .relaxed) == expected)
        #expect(narrow.load(ordering: .relaxed) == UInt16(truncatingIfNeeded: 80_000))
        #expect(pair.load(ordering: .relaxed) == WordPair(first: 80_000, second: 160_000))
        #expect(decimal.load(ordering: .relaxed) == 40_000)
    }

    @Test func `an object that is made once`() async {
        let place = AtomicLazyReference<Thing>()
        #expect(place.load() == nil)
        let winners = Mutex<Set<ObjectIdentifier>>([])
        await threads(8) { _ in
            let winner = ObjectIdentifier(place.storeIfNil(Thing()))
            winners.withLock { _ = $0.insert(winner) }
        }
        #expect(winners.withLock { $0.count } == 1)
        #expect(place.load() != nil)
    }

    @Test func `waiting ends with the time or with a change`() async {
        let gate = Atomic<UInt32>(0), wide = Atomic<UInt64>(0)
        #expect(gate.wait(whileEqualTo: 0, timeoutNanoseconds: 2_000_000) == false)
        #expect(wide.wait(whileEqualTo: 0, timeoutNanoseconds: 2_000_000) == false)
        #expect(gate.wait(whileEqualTo: 1, timeoutNanoseconds: 1_000_000_000) == true)
        // The system says how many still wait, which is neither an error nor the end of the time.
        let early = Atomic(0), awake = Atomic(0)
        await threads(9) { index in
            if index < 8 {
                _ = gate.wait(whileEqualTo: 1, timeoutNanoseconds: 1)
                while gate.load(ordering: .acquiring) == 0 {
                    if !gate.wait(whileEqualTo: 0, timeoutNanoseconds: 20_000_000_000) { early.wrappingAdd(1, ordering: .relaxed) }
                }
                awake.wrappingAdd(1, ordering: .relaxed)
            } else {
                Thread.sleep(forTimeInterval: 0.02)
                gate.store(1, ordering: .releasing)
                for _ in 0..<8 { gate.wakeOne() }
            }
        }
        #expect(early.load(ordering: .relaxed) == 0)
        #expect(awake.load(ordering: .relaxed) == 8)
    }
}
