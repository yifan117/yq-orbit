# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added 20 December 2026 by YQ Software Solutions.
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/"
views = root + "UI/Notch/Notch"
services = root + "Services/Notch/Notch"
usage = root + "Services/AgentUsage/AgentUsage"
print("import Foundation")
print(declaration("Tests/TestSuite.swift", "final class TestSuite {"))
for prefix in ("enum AgentProvider:", "struct AgentTokens:", "struct AgentUsageRecord:"):
    print(declaration(usage + "Models.swift", prefix))
for prefix in ("struct AgentTotals:", "struct AgentBucket:"):
    print(declaration(usage + "Summary.swift", prefix))
for prefix in ("enum NotchMascotMood:", "enum NotchMascotEye:", "struct NotchMascotExpression:", "extension NotchMascotMood {"):
    print(declaration(services + "MascotSupport.swift", prefix))

source = Path("Tests/OrbitWidgets/Checks.swift").read_text()
for name, prefixes in {
    "AgentsView": ("private func hasActivity(", "private func activitySummary("),
    "MascotView": ("func setMood(",),
    "View": ("private var headerFeedback:",),
}.items():
    body = "".join(declaration(views + name + ".swift", "    " + prefix) for prefix in prefixes)
    if name == "View":
        # Match the controls and display inputs supplied by generate_sources.py.
        body = (body.replace("NotchSupport.controls()", "controls")
                .replace("BrightnessService.shared.islandSliderShowsFocusedDisplay", "brightnessSlider"))
    source = source.replace("// Insert " + name, body.replace("private ", ""))

level, = (line for line in Path(services + "Support.swift").read_text().splitlines()
          if line.startswith("    var isLevel:"))
print(source.replace("// Insert isLevel", level))
