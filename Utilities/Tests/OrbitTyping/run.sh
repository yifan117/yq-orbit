#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-typing.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

source = Path("Tests/OrbitTyping/Fixtures.swift.inc").read_text()
def inject(marker, file, *prefixes):
    global source
    path = "Sources/YQUtilities/" + file + ".swift"
    assert source.count("// " + marker) == 1
    source = source.replace("// " + marker, "\n".join(declaration(path, p) for p in prefixes))

inject("SNIPPETS", "Services/Snippets/TextSnippetService",
       "    private func runEventTap()", "    private func clearEventTapThread()", "    private func expand(")
inject("RENAME", "Services/Finder/FinderRenameService", "    private func route(")
inject("ROLES", "Services/Finder/FinderCommands", "enum FinderRenameSupport")
inject("PASTE", "Services/Finder/FinderCutPaste", "    private struct NormalPaste", "    private func postNormalPaste(")
inject("LABEL", "Core/GlobalShortcut", "    private static func derivedLayoutKeyLabel(for code:")
inject("SCHEDULE", "Services/SuperKey/SuperKeySupport", "    struct MappingReapplySchedule")
inject("STEP", "Services/SuperKey/SuperKeyService", "    private func scheduleMappingReapplyStep(")
Path(sys.argv[1]).write_text(declaration("Tests/TestSuite.swift", "final class TestSuite") + source)
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    -target arm64-apple-macosx14.0 Tests/OrbitTypingRegressionTests.swift \
    Sources/YQUtilities/Services/Snippets/TextSnippetSupport.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
