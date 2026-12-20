#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-lyrics.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
notch=Sources/YQUtilities/Services/Notch

python3 -B - > "$scratch/main.swift" <<'PY'
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

radial = "Sources/YQUtilities/Services/RadialMenu/RadialMenuSupport.swift"
print("import Foundation")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(declaration(radial, "struct RadialNowPlayingSnapshot:"))
print(declaration(radial, "enum RadialNowPlayingSupport {"))
print("""
// The settings gates are unrelated to URL construction. No preferences are read.
enum DefaultsKey {
    static let notchLyricsEnabled = "enabled"
    static let notchLyricsOnline = "online"
}
enum AppFeature {
    case notchLyrics
    func isAvailable(in defaults: UserDefaults) -> Bool { false }
}
enum NotchSupport {
    enum Module { case music }
    static func modules(in defaults: UserDefaults) -> [Module] { [] }
    static func isEnabled(in defaults: UserDefaults) -> Bool { false }
}
let suite = TestSuite()
OrbitLyricsRegressionTests.run(suite)
suite.finish()
""")
PY

swiftc -j 1 -swift-version 5 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    "$notch"/Notch{LyricsSupport,MusicSupport,PlaybackCommand,PlaybackSource}.swift \
    Tests/OrbitLyricsRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
