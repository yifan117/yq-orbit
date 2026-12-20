#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20 — Run offline recorder checks against production declarations.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-video.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULE_CACHE_PATH:-$scratch/cache}"

python3 -B - "$scratch/Video.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/Services/"
rec = root + "Recorder/"
editor = rec + "RecorderEditorController.swift"
service = rec + "RecordingShareService.swift"
catalog = rec + "RecorderCursorCatalog.swift"
sharing = rec + "RecordingSharingSupport.swift"
fixture = Path("Tests/OrbitVideo/Fixture.swift.in").read_text()
model = "".join(declaration(editor, "    " + name, scope="final class RecorderEditorModel:")
                for name in ["enum ExportPhase:", "enum ShareFailure:", "private func load()",
                             "fileprivate func rebuildPreview()", "func share(", "private func finishSharing()"])
# Substitute only the dynamic loader. No test ever binds a system cursor function.
cursor = declaration(catalog, "final class RecorderCursorCatalog")
for name in ("dlopen", "dlsym"):
    assert cursor.count(name + "(") == 1
    cursor = cursor.replace(name + "(", "Symbols." + name + "(")
source = fixture.replace("// MODEL", model).replace("// INDEX", declaration(service, "    private func loadRecords("))
source += cursor + declaration(service, "enum RecordingShareError:")
source += declaration(sharing, "struct RecordingShareRecord:") + declaration(sharing, "enum RecordingShareDuration:")
source += declaration(rec + "RecorderTimeline.swift", "protocol RecorderTimelineBlock")
source += declaration(rec + "RecorderTextOverlay.swift", "extension RecorderTimelineBlock")
source += "enum ScreenshotSupport {\n" + declaration(root + "QuickTools/ScreenshotSupport.swift", "    enum BlurStrength {") + "}\n"
source += declaration("Tests/TestSuite.swift", "final class TestSuite")
Path(sys.argv[1]).write_text(source)
PY
services=Sources/YQUtilities/Services
swiftc -j 1 -parse-as-library -target arm64-apple-macosx14.0 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$services"/Recorder/Recorder{Support,TakeStore,BlurRegion}.swift \
    "$services/Audio/BoostLimiter.swift" "$services/Media/MediaSupport.swift" "$services/PrivateFileStore.swift" \
    Tests/OrbitVideoRegressionTests.swift "$scratch/Video.swift" -o "$scratch/check"
"$scratch/check"
