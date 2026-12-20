#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-capsule.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" CFFIXED_USER_HOME="$scratch"

python3 -B - > "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/Notch/"
service = base + "NotchService.swift"
print("import AppKit")
print(declaration("Tests/TestSuite.swift", "final class TestSuite"))
# Pure visit model, excluding preference readers.
print(Path(base + "NotchMascotSupport.swift").read_text().split("enum NotchMascotSupport {")[0])
print(declaration(base + "NotchSectionPaging.swift", "struct NotchSectionScroll"))
print("enum Clock {")
for prefix in ["struct Deadline", "final class Scheduler"]:
    print(declaration("Tests/NotchScreenRefreshTests.swift", "    " + prefix))
print("    enum DispatchQueue { static var main = Scheduler() }")
print("}")
print(Path("Tests/OrbitCapsule/Fixtures.swift").read_text())
print("extension Capsule {")
for prefix in [
    "private func compactGeometry(", "func stop(restoreCapture:", "private func detachCaptureForStop(",
    "private func resumeStandaloneTools(", "func shelfDragMoved(", "private func scheduleTrackNotice(",
    "private func holdEndingTrack(", "private func releaseTrackHold(", "private var screenEdgeClickArea:",
    "private func handleSectionScroll(", "fileprivate func syncMascotVisits(", "fileprivate func endMascotVisit(",
    "private func followUpVisit(", "private func scheduleVisitEnd(", "fileprivate func syncMascotHiding(",
    "func setMascotInBar(", "private func homeVisit(",
]:
    print(declaration(service, "    " + prefix))
print("}")
print(declaration("Tests/NotchCommandBarHeightTests.swift", "enum NotchCommandBarHeightTests"))
print("extension NotchCommandBarHeightTests { final class Service: State {")
print(declaration(service, "    fileprivate func commandBarDidClose()").replace("fileprivate func", "func"))
print(declaration(service, "    func updateCommandBarHeight("))
print("} }")
print(Path("Tests/OrbitCapsuleRegressionTests.swift").read_text())
print(Path("Tests/OrbitCapsule/Checks.swift").read_text())
PY
swiftc -j 1 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$scratch/cache}" "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
