#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20 — Exercise reset requests and shutdown with synthetic dependencies.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/profiles.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/AgentUsage/"
server = base + "AgentCodexServer.swift"
body = "import Foundation\nimport Combine\n"
body += declaration(server, "struct AgentCodexReset:")
body += declaration(server, "struct AgentCodexResetSummary:")
body += "enum AgentCodexServer {\n"
body += declaration(server, "    enum Failure:")
body += declaration(server, "    enum Outcome:")
body += "}\n"
body += declaration(base + "AgentCodexResetService.swift", "final class AgentCodexResetService:")
body += "extension Conversation {\n"
body += declaration(base + "AgentCLIConversation.swift", "    func end()")
body += "}\n"
Path(sys.argv[1]).write_text(body + Path("Tests/OrbitProfiles/Checks.swift").read_text())
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" "$scratch/main.swift" -o "$scratch/checks"
"$scratch/checks"
