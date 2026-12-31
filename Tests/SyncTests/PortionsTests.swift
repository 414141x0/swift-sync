import Dispatch
import Sync
import Testing

@Suite struct PortionsTests {
    struct Odd: Error {}

    @Test(arguments: [0, 1, 99, 100, 101, 100_003]) func `each element is given away once`(_ n: Int) async {
        var a = [Int](repeating: 0, count: n), all = a.mutableSpan
        let isEmpty = all.withPortions { portions in
            DispatchQueue.concurrentPerform(iterations: 8) { _ in portions.forEach(100) { place, part in for i in part.indices { part[i] += place.lowerBound + i + 1 } } }
            return portions.isEmpty && portions.count == n
        }
        #expect(isEmpty)
        #expect(a == Array(1..<n + 1))
    }
    @Test func `what can't be copied can be given away`() {
        struct Counter: ~Copyable, Sendable { var n = 0 }
        var a = UniqueArray<Counter>(capacity: 20)
        for _ in 0..<20 { a.append(Counter()) }
        do {
            var all = a.mutableSpan
            all.withPortions { portions in DispatchQueue.concurrentPerform(iterations: 4) { _ in portions.forEach(1) { place, part in part[0].n = place.lowerBound } } }
        }
        for i in 0..<20 { let n = a[i].n; #expect(n == i) }
    }
    @Test func `errors come out, and nothing more is given away after the end`() {
        var a = [1, 2, 3, 4], all = a.mutableSpan
        let (first, isOdd, third, last) = all.withPortions { portions in
            let first = portions.takeNext(1) { $1[0] }
            var isOdd = false
            do throws(Odd) { let _: Int? = try portions.takeNext(1) { (_, _) throws(Odd) in throw Odd() } } catch { isOdd = true }
            let third = portions.takeNext(1) { place, _ in place.lowerBound }
            portions.close()
            return (first, isOdd, third, portions.takeNext(1) { place, _ in place.lowerBound })
        }
        #expect(first == 1 && isOdd && third == 2 && last == nil)
    }
}
