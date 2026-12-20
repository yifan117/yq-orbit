#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-providers.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
python3 -B - "$scratch/main.swift" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "Tests")
from generate_sources import declaration

base = "Sources/YQUtilities/Services/"
def parts(file, *prefixes):
    return "".join(declaration(base + "AgentUsage/" + file + ".swift", p) for p in prefixes)

def methods(host, file, *names):
    code = parts(file, *("    private func " + name + "(" for name in names))
    return "extension " + host + " {\n" + code.replace("private func", "func") + "}\n"

body = "import Foundation\nimport Darwin\n"
body += declaration("Tests/TestSuite.swift", "final class TestSuite")
body += declaration(base + "BoundedProcessRunner.swift", "final class BoundedProcessCancellation:")
body += parts("AgentUsageModels", "enum AgentProvider:", "struct AgentTokens:", "struct AgentLimitWindow:", "struct AgentLimits:")
body += parts("AgentPricing", "enum AgentServiceTier:")
body += parts("AgentLogParser", "struct CursorUnmeteredResponse:", "struct AgentLogState:", "struct OpenCodeSessionState:")
body += "enum AgentLogParser {\n" + parts("AgentLogParser", "    static func cursorProject(",
    "    private static func cursorHome(", "    private static func resolveHyphenatedPath(",
    "    static func projectName(", "    static func native(") + "}\n"
body += "extension CursorTranscriptFiles {\n" + parts("AgentUsageStore", "    init(directory: URL, session:",
    "    init(path: String) {") + "}\n"
body += parts("CodexAccountLimits", "struct CodexAccountProfile:", "enum CodexAccountUsageError:")
reader = parts("CodexAccountLimits", "enum CodexAccountUsageReader")
body += reader[:reader.index("    static func environment(")] + "}\n#sourceLocation()\n"
body += parts("CodexProfileLimitsService", "struct CodexProfileLimitsState:")
body += "extension Profiles {\n" + parts("CodexProfileLimitsService", "    func refresh(", "    func pageDidDisappear(") + "}\n"
body += methods("Profiles", "CodexProfileLimitsService", "promoteWaitingCheck")
body += "extension Service {\n" + parts("AgentUsageService", "    func syncWithPreferences(") + "}\n"
body += methods("Service", "AgentUsageService", "beginReading", "watch", "readClaudePlan")
body += "extension AgentUsagePollingTests { final class Host: Fixture {\n"
body += parts("AgentUsageService", "    private func syncPolling(").replace("private func", "func") + "} }\n"
view = "../../UI/Notch/NotchAgentsView"
body += parts(view, "private struct NotchAgentAccount {").replace("private struct", "struct")
body += methods("Cards", view, "account", "codexFailure")
body += Path("Tests/OrbitProviders/Checks.swift").read_text()
Path(sys.argv[1]).write_text(body)
PY
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    Sources/YQUtilities/Services/AgentUsage/AgentCLIConversation.swift \
    Tests/{AgentUsagePollingTests,OrbitProvidersRegressionTests}.swift \
    "$scratch/main.swift" -o "$scratch/checks"
"$scratch/checks" "$scratch"
