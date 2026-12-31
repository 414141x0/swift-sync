#!/bin/zsh
# Runs the standard library's own tests for `Synchronization` with this package in its place, to see that nothing is missing or different.
#
#   zsh Tools/standard-tests.sh <a checkout of github.com/swiftlang/swift>
#
# The tests stay as they are, except for `@available` lines that only make sense inside the standard library. `SWIFT_TOOLCHAIN` chooses the compiler.
set -euo pipefail

root=${0:A:h:h}
swift=${1:?"Where is the checkout of swiftlang/swift?"}
swift=${swift:A}
compiler=${SWIFT_TOOLCHAIN:+$SWIFT_TOOLCHAIN/bin/}swiftc
tests=$swift/test/stdlib/Synchronization
out=$root/.build/standard-tests
mkdir -p $out/tests
cd $out

common=(-target arm64-apple-macos27.0 -sdk "$(xcrun --show-sdk-path)" -I . -I $root/Sources/CSync/include)
library=(-parse-as-library -emit-module -emit-library -static)
features=(-enable-experimental-feature RawLayout -enable-experimental-feature StaticExclusiveOnly -enable-experimental-feature BuiltinModule -enable-experimental-feature Extern -enable-experimental-feature Lifetimes)

print '@_exported import Sync' > Synchronization.swift
cat > StdlibUnittest.swift <<'EOF'
// As much of the standard library's test library as these tests use.
import Darwin
nonisolated(unsafe) var tests: [() -> Void] = [], checks = 0, failures = 0
func check(_ ok: Bool, _ line: UInt) { checks += 1; if !ok { failures += 1; print("  failed: line \(line)") } }
public final class TestSuite { public init(_ name: String) {}; public func test(_ name: String, _ body: @escaping () -> Void) { tests.append(body) } }
public func expectEqual<T: Equatable>(_ a: T, _ b: T, _ text: String = "", line: UInt = #line) { check(a == b, line) }
public func expectNotEqual<T: Equatable>(_ a: T, _ b: T, _ text: String = "", line: UInt = #line) { check(a != b, line) }
public func expectNil<T>(_ a: T?, line: UInt = #line) { check(a == nil, line) }
public func expectNotNil<T>(_ a: T?, line: UInt = #line) { check(a != nil, line) }
public func expectTrue(_ a: Bool, _ text: String = "", line: UInt = #line) { check(a, line) }
public func expectFalse(_ a: Bool, _ text: String = "", line: UInt = #line) { check(!a, line) }
public func expectUnreachable(_ text: String = "", line: UInt = #line) { check(false, line) }
public func runAllTests() { for test in tests { test() }; print("\(tests.count) tests, \(checks) checks, \(failures) failed"); exit(failures == 0 ? 0 : 1) }
public final class LifetimeTracked: Equatable {
    nonisolated(unsafe) public static var instances = 0
    public let value: Int
    public init(_ value: Int) { self.value = value; Self.instances += 1 }
    deinit { Self.instances -= 1 }
    public static func == (a: LifetimeTracked, b: LifetimeTracked) -> Bool { a.value == b.value }
}
EOF

for template in $tests/Atomics/Basics/*.swift.gyb; do
    (cd ${template:h} && PYTHONPATH=$swift/utils PYTHONDONTWRITEBYTECODE=1 python3 $swift/utils/gyb.py --line-directive '' -D CMAKE_SIZEOF_VOID_P=8 -o $out/tests/${template:t:r:r}.swift $template)
done
cp $tests/Disconnected.swift $tests/Atomics/*.swift $tests/Mutex/*.swift tests/
xcrun clang -target arm64-apple-macos27.0 -O2 -I $root/Sources/CSync/include -c $root/Sources/CSync/csync.c -o csync.o

failed=0
for level in -O -Onone; do
    $compiler $common $features $level -wmo -swift-version 6 $library -module-name Sync -o libSync.a $root/Sources/Sync/*.swift
    $compiler $common $level -swift-version 5 $library -module-name Synchronization -o libSynchronization.a Synchronization.swift
    $compiler $common $level -swift-version 5 $library -module-name StdlibUnittest -o libStdlibUnittest.a StdlibUnittest.swift
    for file in tests/*.swift; do
        name=${file:t:r}
        mkdir -p programs/$name
        sed -E 's/if #available\(SwiftStdlib [0-9.]+, \*\)/if true/; s/^ *@available\(SwiftStdlib [0-9.]+, \*\)//' $file > programs/$name/main.swift
        version=5
        [[ $name == Disconnected ]] && version=6
        if $compiler $common $level -swift-version $version -suppress-warnings programs/$name/main.swift libSynchronization.a libSync.a libStdlibUnittest.a csync.o -o programs/$name/run; then
            programs/$name/run > programs/$name/result || failed=1
            print -- "$level $name: $(tail -1 programs/$name/result)"
        else
            print -- "$level $name: doesn't compile"
            failed=1
        fi
    done
done
exit $failed
