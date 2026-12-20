#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added 20 December 2026 by YQ Software Solutions.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-banners.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" CFFIXED_USER_HOME="$scratch"
python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/Notch/"
service = base + "NotchService.swift"
hover = "Tests/NotchHoverTests.swift"
print("import AppKit")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
print(declaration(base + "NotchSupport.swift", "struct NotchHoverState"))
print("enum NotchSupport {")
print(declaration(base + "NotchSupport.swift", "    static func closesOnPointerExit("))
print("}")
for prefix in ["struct RadialNowPlayingSnapshot:", "enum RadialNowPlayingSupport {"]:
    print(declaration("Sources/YQUtilities/Services/RadialMenu/RadialMenuSupport.swift", prefix))
print("enum NotchPlaybackSource {")
print(declaration(base + "NotchPlaybackSource.swift", "    static func decodePID("))
print("}")
print(declaration(base + "NotchPlaybackCommand.swift", "struct NotchPlaybackContext:"))
print(declaration(base + "NotchMusicSupport.swift", "struct NotchPlayback:"))
print(Path(base + "NotchMascotSupport.swift").read_text().split("enum NotchMascotSupport {")[0])
print("enum Clock {")
for prefix in ["struct Deadline", "final class Scheduler"]:
    print(declaration("Tests/NotchScreenRefreshTests.swift", "    " + prefix))
print("    enum DispatchQueue { static var main = Scheduler() }\n}")
print(Path("Tests/OrbitBanners/Fixtures.swift").read_text())
print("extension NotchHoverTests {")
for prefix in ["final class NSEvent {", "final class Host {", "struct NotchCompactMusicSnapshot:"]:
    print(declaration(hover, "    " + prefix))
print("}\nextension NotchHoverTests.Service {")
for method in ["syncHoverExitMonitoring", "removeHoverExitMonitors", "endMusicStripSong",
               "musicStripHolds", "endMusicStripRequest"]:
    print(declaration(service, "    private func " + method + "(").replace("private func", "func", 1))
print("}\nextension Companion {")
print(declaration(service, "    private func scheduleVisitEnd("))
print(declaration(service, "    fileprivate func mascotReturnedToRest("))
print("}")
print(Path("Tests/OrbitBannersRegressionTests.swift").read_text())
print(Path("Tests/OrbitBanners/Checks.swift").read_text())
PY
swiftc -j 1 -swift-version 5 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$scratch/cache}" \
    "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
