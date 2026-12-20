#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20 — Compile isolated account checks from production declarations.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/accounts.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/AgentUsage/"
def extract(file, *prefixes):
    return "".join(declaration(base + file + ".swift", p) for p in prefixes)

def methods(host, file, *names):
    return "extension " + host + " {\n" + extract(file, *names).replace("private func", "func") + "}\n"

body = "import Foundation\n" + declaration("Tests/TestSuite.swift", "final class TestSuite")
body += extract("AgentUsageStore", "final class AgentUsageStore", "private extension AgentLiveSession",
                "struct AgentSessionRegistry:")
body += extract("AgentCodexServer", "struct AgentCodexReset:", "struct AgentCodexResetSummary:")
body += methods("AgentCodexServer", "AgentCodexServer", "    static func summary(", "    static func limits(")
body += methods("AgentCLIConversation", "AgentCLIConversation", "    func send(")
body += methods("Claude", "AgentClaudeServer", "    enum Failure:", "    private static func newest(",
                "        private func ask(").replace("private static func", "static func")
body += methods("Service", "AgentUsageService", *["    private func " + name + "(" for name in
                ("saveProgress", "watchNetwork", "recordConnectivity", "report", "checkLimits")])
body += methods("Profiles", "CodexProfileLimitsService", "    private func startNext(", "    private func startCheck(")
body += Path("Tests/OrbitAccounts/Checks.swift").read_text()
Path(sys.argv[1]).write_text(body)
PY
src=Sources/YQUtilities/Services/AgentUsage
swiftc -j 1 -whole-module-optimization -Onone -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    "$src"/{AgentUsageModels,AgentPricing,AgentUsageSummary,AgentLogObject,AgentLogParser}.swift \
    "$src"/Harness/{AgentHarness,Claude,Codex,Copilot,OpenCode,Cursor}Reader.swift \
    Tests/OrbitAccountsRegressionTests.swift "$scratch/main.swift" -o "$scratch/checks"
"$scratch/checks" "$scratch"
