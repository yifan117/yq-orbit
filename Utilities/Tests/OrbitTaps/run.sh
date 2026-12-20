#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-taps.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"

# Use the shared extraction for the actual stream callback, probe and atomic flags.
python3 -B - "$scratch" > "$scratch/Taps.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
import generate_sources as sources

sources.OUTPUT = Path(sys.argv[1])
sources.main()
rec = "Sources/YQUtilities/Services/Recorder/"
support = rec + "RecorderSupport.swift"
print("import AVFoundation")
print(sources.declaration("Tests/TestSuite.swift", "final class TestSuite"))
print("final class RecorderCaptureEngine {")
print(sources.declaration(rec + "RecorderCaptureEngine.swift", "    enum Kind {"))
print("}\nenum RecorderSupport {")
for line in Path(support).read_text().splitlines():
    if line.startswith("    static let appTapSettling "):
        print(line)
print(sources.declaration(support, "    static func trustsSystemAudioTap("))
print(sources.declaration(support, "    static func streamSoundCountsAgainstTap("))
print("}")
PY
cat >> "$scratch/Taps.swift" <<'SWIFT'
@main enum Runner {
    static func main() {
        let suite = TestSuite()
        RecorderSystemAudioTrustTests.run(suite)
        OrbitTapsRegressionTests.run(suite)
        suite.finish()
    }
}
SWIFT
swiftc -swift-version 5 -j 1 -parse-as-library -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$scratch/Taps.swift" "$scratch/RecorderSystemAudioTrust.swift" \
    Tests/RecorderSystemAudioTrustTests.swift Tests/OrbitTapsRegressionTests.swift -o "$scratch/check"
"$scratch/check"
