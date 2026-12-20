#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions on 2026-12-20 for isolated status checks.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-status.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"
python3 -B - "$scratch/Status.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

source = "import SwiftUI\nimport os.log\n" + declaration("Tests/TestSuite.swift", "final class TestSuite")
base = "Sources/YQUtilities/"
def members(probe, file, *prefixes, container="extension"):
    global source
    source += container + " " + probe + " {\n"
    for prefix in prefixes:
        builder = prefix.startswith("@ ")
        body = declaration(base + file + ".swift", "    " + (prefix[2:] if builder else prefix))
        if builder:
            body = body.replace("\n    private ", "\n    @ViewBuilder private ", 1)
        source += body
    source += "}\n"

members("SpaceHopSupport", "Services/Switcher/SpaceHopSupport",
        "static func isParkedOnHiddenSpace(", container="enum")
members("StatusItemAnchorSupport", "App/StatusItemAnchorSupport",
        "static func handbackWouldSwitchDesktop(", container="enum")
members("Desktop", "App/AppDelegate", "private func handbackWouldSwitchDesktop(", "private func normalWindowID(")
members("Notifications", "Services/Notifier", "private static func post(", "private static func makeRequest(")
members("Gallery", "Services/Wallpaper/WallpaperService", "private func remember(",
        "private func bookmarkSource(", "private func revealSource(")
members("Backup", "Services/Wallpaper/WallpaperStore", "static func migrateLegacyBackupIfNeeded(")
source += declaration(base + "Services/Feedback/FeedbackService.swift", "enum FeedbackError:")
members("Feedback", "UI/Feedback/FeedbackView", "private var canSend:", "private func send(",
        "private func submissionErrorText(")
source += Path("Tests/OrbitStatus/Services.swift").read_text()
source += declaration(base + "UI/Theme.swift", "enum PanelMetricColor")
panel = "UI/MenuPanel/MenuPanelView"
source += declaration(base + panel + ".swift", "struct KeepAwakeChipStyle:")
source += declaration(base + panel + ".swift", "enum PanelRowMetrics")
members("Panel", panel, "@ private var automationSummaryBadges:", "private var automationIcons:",
        "private var statusLine:", "private enum SessionStatus", "private var sessionStatus:",
        "private func durationChip(", "private func durationLabel(", "private var showsSessionPick:",
        "private var rowContent:", "@ViewBuilder private var toggleDescription:", "private func rowButton(")
members("Panel", "UI/MenuPanel/MetricDetailView", "private var summaryColor:")
members("Panel", "UI/MenuPanel/SystemSection", "@ private func breakdownList(",
        "@ private func temperatureGrid(", "@ViewBuilder private var temperatureReadings:")
members("Settings", "UI/Settings/FeatureHubSettings", "private func groupCard(", "private func groupExpansion(",
        "@ViewBuilder private var monitorAvailabilityNote:")
members("Settings", "UI/Settings/SettingsView", "@ private func sidebar(", "private func searchableSidebar(")
members("Mixer", "UI/MenuPanel/MixerSection", "@ private var rowList:", "private var microphonePicker:",
        "private func microphoneRoute(", "private func microphoneGain(", "private func microphoneIcon(",
        "@ViewBuilder private func microphoneMessages(")
source += Path("Tests/OrbitStatus/Views.swift").read_text()
Path(sys.argv[1]).write_text(source)
PY
swiftc -j 1 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH" -parse-as-library \
    Sources/YQUtilities/Services/Audio/MixerRoutingSupport.swift Tests/OrbitStatusRegressionTests.swift \
    "$scratch/Status.swift" -o "$scratch/check"
"$scratch/check"
