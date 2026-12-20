#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Created by YQ Software Solutions, 20 December 2026.
set -eu
cd "$(dirname "$0")/../.."
python3 -B - <<'PY'
from pathlib import Path
import os
import subprocess
import sys
import tempfile

sys.path.insert(0, "Tests")
from generate_sources import declaration

display = "Sources/YQUtilities/Services/Display/"
source = Path("Tests/OrbitDisplays/Presentation.swift.in").read_text()
for marker, file, members in [
    ("// PRESENTER", "BrightnessOSD", ["    private final class Presenter {"]),
    ("// RENDERER", "ExtraBrightnessService", ["    private struct Surface {",
                                             "    private func presentTrigger(",
                                             "    private func render(wait:",
                                             "    private func present(_ surfaces:"]),
]:
    assert source.count(marker) == 1
    source = source.replace(marker, "".join(declaration(display + file + ".swift", m) for m in members))

with tempfile.TemporaryDirectory(prefix="orbit-displays-") as tmp:
    path = Path(tmp)
    (path / "main.swift").write_text(source)
    env = dict(os.environ, TMPDIR=tmp)
    subprocess.run(["swiftc", "-j", "1", "-module-cache-path", env.get("SWIFT_MODULECACHE_PATH", str(path / "cache")),
                    str(path / "main.swift"), "-o", str(path / "checks")], check=True, env=env)
    subprocess.run([str(path / "checks")], check=True, env=env)
PY
