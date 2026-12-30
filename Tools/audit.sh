#!/bin/zsh
# Pure Embedded Swift audit & verification for swift-sync:
# 1. Compiles CSync with full Clang hardening: -fbounds-safety -Wlifetime-safety -Wfunction-effects -ftrivial-auto-var-init=zero -Wall -Wextra -Werror
# 2. Verifies zero Apple framework imports (pure Embedded Swift + CSync + Builtin)
# 3. Compiles Sync in pure Embedded Swift (-strict-memory-safety -warnings-as-errors) for BOTH macOS (apple-m1) & iOS (arm64-apple-ios27.0, apple-a15)
# 4. Links & runs a standalone pure Embedded Swift verification binary linked ONLY against libSystem.B.dylib!
set -euo pipefail

root=${0:A:h:h}
TC_DEFAULT="${SWIFT_TOOLCHAIN:-$HOME/Library/Developer/Toolchains/swift-DEVELOPMENT-SNAPSHOT-2026-08-21-a.xctoolchain/usr}"
TC=$([[ -x "$TC_DEFAULT/bin/swiftc" ]] && echo "$TC_DEFAULT" || dirname "$(dirname "$(which swiftc)")")
swiftc="$TC/bin/swiftc"
clang="$TC/bin/clang"
ld="/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/ld"

print "=== 1. Auditing swift-sync (zero Apple frameworks, zero stdlib Synchronization imports) ==="
if grep -rnE '^\s*(public\s+|internal\s+|private\s+|fileprivate\s+|package\s+)?import\s+(Foundation|UIKit|AppKit|SwiftUI|Darwin|Dispatch|Synchronization|os)\b' "$root/Sources/Sync"; then
    print "ERROR: Found forbidden import in Sources/Sync!"
    exit 1
fi
print "Zero Apple/Synchronization imports in Sync: OK"

build_target() {
    local target_os=$1
    local triple sdk cpu
    if [[ "$target_os" == "ios" ]]; then
        sdk="/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
        triple="arm64-apple-ios27.0"
        cpu="apple-a15"
    else
        sdk="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
        triple="arm64-apple-macos27.0"
        cpu="apple-m1"
    fi

    local out="$root/.build/embedded/$target_os"
    mkdir -p "$out"

    print "=== Compiling CSync ($target_os, -fbounds-safety -Wlifetime-safety -Wfunction-effects) ==="
    "$clang" -target "$triple" -mcpu="$cpu" -isysroot "$sdk" -O2 \
        -fbounds-safety -Wlifetime-safety -Wfunction-effects -ftrivial-auto-var-init=zero \
        -Wall -Wextra -Werror \
        -I "$root/Sources/CSync/include" \
        -c "$root/Sources/CSync/csync.c" -o "$out/CSync.o"

    print "=== Compiling Sync ($target_os Embedded Swift, -target-cpu $cpu) ==="
    "$swiftc" \
        -target "$triple" -Xfrontend -target-cpu -Xfrontend "$cpu" -sdk "$sdk" \
        -O -wmo -swift-version 6 \
        -enable-experimental-feature Embedded \
        -enable-experimental-feature Lifetimes \
        -enable-experimental-feature RawLayout \
        -enable-experimental-feature StaticExclusiveOnly \
        -enable-experimental-feature BuiltinModule \
        -enable-experimental-feature Extern \
        -strict-memory-safety -warnings-as-errors \
        -enable-upcoming-feature InternalImportsByDefault \
        -enable-upcoming-feature NonisolatedNonsendingByDefault \
        -I "$root/Sources/CSync/include" \
        -parse-as-library -module-name Sync \
        -emit-module -emit-module-path "$out/Sync.swiftmodule" \
        -emit-object -o "$out/Sync.o" \
        "$root"/Sources/Sync/*.swift
    print "Sync ($target_os): ok ($(stat -f %z "$out/Sync.o") bytes)"
}

build_target macos
build_target ios

# Standalone pure Embedded Swift consumer test (ZERO RawLayout/StaticExclusiveOnly/BuiltinModule flags needed by consumers!)
out="$root/.build/embedded/macos"
sdk="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
cat <<'EOF' > "$out/EmbeddedSmoke.swift"
import Sync

struct ClockSnap: BitwiseCopyable, Sendable { var a: UInt64; var b: UInt64 }

@main struct EmbeddedSmoke {
    static func main() {
        precondition(MemoryLayout<Mutex<Int>>.size == 16)
        precondition(MemoryLayout<FastMutex<Int>>.size == 16)
        precondition(MemoryLayout<CacheAligned<Atomic<Int>>>.stride >= 128)

        let m = Mutex(10)
        precondition(m.withLock { $0 += 32; return $0 } == 42)

        let fm = FastMutex(1)
        precondition(fm.withLock { $0 += 2; return $0 } == 3)

        let seq = SeqLock(ClockSnap(a: 7, b: 9))
        seq.write(ClockSnap(a: 11, b: 13))
        let snap = seq.read()
        precondition(snap.a == 11 && snap.b == 13)

        let rw = RWLock(100)
        rw.withWriteLock { $0 += 23 }
        precondition(rw.withReadLock { $0 } == 123)

        let once = OnceCell<Int>()
        precondition(once.getOrInitialize { 777 } == 777 && once.isInitialized)

        let pair = Atomic(WordPair(first: 3, second: 4))
        let r = pair.compareExchange(expected: WordPair(first: 3, second: 4), desired: WordPair(first: 9, second: 10), ordering: .acquiringAndReleasing)
        precondition(r.exchanged && pair.load(ordering: .acquiring) == WordPair(first: 9, second: 10))

        let waitWord = Atomic<UInt32>(0)
        precondition(!waitWord.wait(whileEqualTo: 0, timeoutNanoseconds: 1_000_000))
        HardwareSync.speculationBarrier()

        print("swift-sync pure Embedded Swift smoke: ALL PASSED")
    }
}
EOF

"$swiftc" \
    -target arm64-apple-macos27.0 -Xfrontend -target-cpu -Xfrontend apple-m1 -sdk "$sdk" \
    -O -wmo -swift-version 6 \
    -enable-experimental-feature Embedded -enable-experimental-feature Lifetimes \
    -strict-memory-safety -warnings-as-errors \
    -enable-upcoming-feature InternalImportsByDefault \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -I "$out" -I "$root/Sources/CSync/include" \
    -parse-as-library -module-name EmbeddedSmoke \
    -emit-object -o "$out/EmbeddedSmoke.o" "$out/EmbeddedSmoke.swift"

"$clang" -target arm64-apple-macos27.0 -isysroot "$sdk" -fuse-ld="$ld" \
    "$out/CSync.o" "$out/Sync.o" "$out/EmbeddedSmoke.o" \
    -Wl,-dead_strip -Wl,-dead_strip_dylibs -Wl,-x -Wl,-no_exported_symbols \
    -o "$out/EmbeddedSmoke"

"$out/EmbeddedSmoke"
print "EmbeddedSmoke binary size: $(stat -f %z "$out/EmbeddedSmoke") bytes"
print "Exported global symbols: $("$TC/bin/llvm-nm" -g --defined-only "$out/EmbeddedSmoke" | wc -l | tr -d ' ')"
"$TC/bin/llvm-objdump" --macho --dylibs-used "$out/EmbeddedSmoke"
print "=== swift-sync Pure Embedded Swift Audit Complete ==="
