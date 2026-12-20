# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions

from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/"
services = root + "Services/Notch/Notch"
views = root + "UI/Notch/Notch"
radial = root + "Services/RadialMenu/RadialMenuSupport.swift"

print("import SwiftUI\nimport CoreServices")
print(declaration("Tests/TestSuite.swift", "final class TestSuite {"))
for prefix in ["struct RadialNowPlayingSnapshot:", "enum RadialNowPlayingSupport {"]:
    print(declaration(radial, prefix))
print(declaration(services + "MusicSupport.swift", "struct NotchPlayback:"))
print(declaration(services + "LyricsSupport.swift", "struct NotchMusicIdentity:"))
for prefix in ["struct NotchNotificationContent:", "struct NotchSystemNotification:",
               "struct NotchNotificationInbox {", "enum NotchNotificationSupport {"]:
    print(declaration(services + "NotificationSupport.swift", prefix))
for prefix in ["enum NotchControlSetupRequirement:", "enum NotchControlItem:"]:
    print(declaration(services + "Support.swift", prefix))

# Reuse the repository's deterministic scheduler and simulated permission system.
print("enum NotchMusicCommandContract {")
print(declaration("Tests/NotchMusicHardeningTests.swift", "    final class Scheduler {"))
print("}")
for prefix in ["enum NotchMusicAutomationFlowContract {", "extension NotchMusicAutomationFlowContract.NotchMusicAutomation.Target {"]:
    print(declaration("Tests/NotchMusicAutomationTests.swift", prefix))

source = Path("Tests/OrbitNotices/Checks.swift").read_text()
reach, = [line for line in Path(services + "Support.swift").read_text().splitlines()
          if line.startswith("    static let statusItemReach:")]
source = source.replace("    // Insert Support", reach + "\n    // Insert Support")
for name, prefixes in {
    "LyricsSupport": ["static func lookupURL(", "private static func validatedAlbum(", "private static func lyricsURL(",
                      "static func searchURLs(", "private static func folded(",
                      "private static func searchText(", "private static func artistNames(", "static func catalogAlbum("],
    "Support": ["static func yieldsToStatusItem("],
    "BrowserArtwork": ["private func youTubeTabs(", "private func download("],
    "DownloadService": ["func syncWithPreferences()", "private enum SavedFolder {", "private func savedFolder()"],
    "MusicAutomation": ["static func send("],
    "MusicService": ["private struct AutomationAction {", "private func receiveValidation(", "private func cancelAutomationAction()"],
    "ShuffleService": ["private func requestAccess("],
    "NotificationReader": ["static func source("],
    "NotificationService": ["private func scan()", "private func finishScan("],
    "WindowHost": ["func orderFrontForRelocation()", "static func overviewIsVisible(", "private static func isOverviewWindow("],
    "AgentsView": ["@ViewBuilder private func split(", "private struct UsageSplit {"],
    "CapsuleViews": ["private var resting:", "@ViewBuilder private var batteryReading:", "@ViewBuilder private var playerReading:"],
}.items():
    path = (views if name in ("AgentsView", "CapsuleViews") else services) + name + ".swift"
    marker = "// Insert " + name + "\n"
    assert source.count(marker) == 1, name
    source = source.replace(marker, "".join(declaration(path, "    " + p) for p in prefixes))
print(source)
