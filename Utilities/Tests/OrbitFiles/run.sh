#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20: Exercise installation and undo with in-memory doubles.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-files.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

def methods(file, names):
    source = "Sources/YQUtilities/Services/" + file + ".swift"
    return "\n".join(declaration(source, "    " + name) for name in names)

fixture = Path("Tests/OrbitFiles/Fixtures.swift").read_text()
disk = methods("DiskImageInstaller/DiskImageInstallerService", [
    "private struct FileIdentity:", "private struct Candidate {", "private enum InstallFailure {",
    "private enum InstallOutcome {", "private struct InstallResult {", "private struct CommandResult {",
    "private func install(", "private static func publish(", "private static func finishInstallation("])
organizer = methods("ManagedDownloads/WhatsAppDownloadOrganizer", [
    "struct Record:", "private struct UndoTransaction:", "private struct Settings {", "private struct RunResult {",
    "private struct Batch {", "private static func organize(", "private static func firstValidRecordIndex(",
    "private static func performUndo(", "private static func reverse("])
keys = methods("Finder/FinderCutPaste", [
    "private enum CommandAction {", "private func action(", "private func handle("])
stream = declaration("Sources/YQUtilities/Services/Update/UpdateService.swift",
                     "final class BoundedUpdateDownloadDelegate:")
fixture = fixture.replace("    // KEYS", keys).replace("// DOWNLOAD", stream)
Path(sys.argv[1]).write_text(fixture.replace("    // INSTALL", disk).replace("    // ORGANIZE", organizer))
PY
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    Sources/YQUtilities/Services/ManagedDownloads/WhatsAppDownloadSupport.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
