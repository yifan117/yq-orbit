#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-tracks.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/"
notch = root + "Services/Notch/Notch"
radial = root + "Services/RadialMenu/RadialMenuSupport.swift"
art = "Tests/NotchBrowserArtworkLifecycleTests.swift"
code = "import AppKit\nimport Accelerate\nimport CoreAudio\n"
code += declaration("Tests/TestSuite.swift", "final class TestSuite {")
code += declaration(radial, "struct RadialNowPlayingSnapshot:")
code += declaration(radial, "enum RadialNowPlayingSupport {")
code += declaration(notch + "MusicSupport.swift", "struct NotchPlayback:")
code += declaration(art, "enum NotchBrowserArtworkLifecycleTests {")
code += "extension NotchBrowserArtworkLifecycleTests { final class Service: Fixture {\n"
for prefix in ["private struct Lookup {", "func artwork(", "func request(", "func cancel()",
               "private func accepts(", "private func load(", "private func attempt(", "private func retry(",
               "private func store(", "private func finish(", "private func download("]:
    code += declaration(notch + "BrowserArtwork.swift", "    " + prefix).replace("    private ", "    ", 1)
code += "} }\n"
fixture = Path("Tests/OrbitTracks/Checks.swift.in").read_text()
for name, prefixes in {
    "AudioLevelService": ["private func analyse()", "private func prepareAnalysisWindow(", "private static func destroy("],
    "NotificationReader": ["convenience init(pid:", "private static func activeDisplayFrames("],
    "NotificationReaderCore": ["private func fetch<"],
    "NotificationService": ["private func prehide(", "private func scheduleScan()", "private func deferScanWhileReading()",
                            "private func closeNative(", "private func performNativeClose("],
    "LyricsService": ["private func cacheArtist("],
    "MediaWorkspaceView": ["private func setInputs("],
}.items():
    path = root + "UI/Media/" + name if name == "MediaWorkspaceView" else notch + name
    marker = "// Insert " + name + "\n"
    assert fixture.count(marker) == 1
    fixture = fixture.replace(marker, "".join(declaration(path + ".swift", "    " + p) for p in prefixes))
Path(sys.argv[1]).write_text(code + fixture)
PY
notch=Sources/YQUtilities/Services/Notch
swiftc -j 1 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$scratch/cache}" \
    "$notch"/Notch{MusicAutomation,MusicAutomationSupport,PlaybackCommand,PlaybackSource,AudioLevelSupport}.swift \
    Sources/YQUtilities/Services/Media/MediaSupport.swift Tests/OrbitTracksRegressionTests.swift \
    "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
