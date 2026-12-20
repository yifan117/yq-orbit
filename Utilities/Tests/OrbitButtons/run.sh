#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-buttons.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"

python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

root = "Sources/YQUtilities/"
services = root + "Services/"
settings = root + "UI/Settings/"
radial = services + "RadialMenu/"
mouse = services + "MouseNavigation/MouseNavigation"
buttons = services + "MouseButtons/MouseButtonShortcut"
model = radial + "RadialMenuSupport.swift"
editor = settings + "RadialMenuSettings.swift"
host = "\n".join(p.read_text() for p in sorted(Path("Tests/OrbitButtons").glob("*.swift")))

def insert(name, path, *prefixes, transform=lambda s: s):
    global host
    marker = "// Insert " + name + "\n"
    assert host.count(marker) == 1, marker
    bodies = "".join(declaration(path, prefix) for prefix in prefixes)
    host = host.replace(marker, transform(bodies) + "\n")

def view(s):
    return s.replace("    private var ", "    @ViewBuilder private var ", 1)

def item(body):
    fields, marker, _ = body.partition("    var tool:")
    assert marker
    return fields + "#sourceLocation()\n" + declaration(model, "    var mediaKey:") + "}\n"

insert("suite", "Tests/TestSuite.swift", "final class TestSuite")
insert("item", model, "struct RadialMenuItem:", transform=item)
insert("models", model, "enum RadialMenuMediaKey:", "struct RadialNowPlayingSnapshot:",
       "enum RadialNowPlayingState:", "enum RadialNowPlayingSupport {")
insert("players", radial + "RadialNowPlayingService.swift", "    static func runningApplication(",
       "    static func playerApplication(", "    static func open(")
insert("chooser", editor, "    private func choose(applications:", "    private func applyChosen(",
       transform=lambda body: body.replace("private func", "func"))
insert("toggle", radial + "RadialMenuService.swift", "    func toggleFromTrackpad(", "    private func trackpadProfile(")
insert("focus", services + "FocusFollowsMouse/FocusFollowsMouseService.swift", "    private func focusedWindowBlocks(")
insert("guard", services + "MouseAcceleration/MouseAccelerationGuard.swift",
       "        fileprivate init?()", "        private static func cleanupProcess(")
insert("keys", mouse + "Keys.swift", "    struct Shortcut:", "    static func commandStroke(")
insert("command", mouse + "Service.swift", "    private func postCommand(")
insert("button support", buttons + "Support.swift", "    static func isPressed(")
insert("buttons", buttons + "Service.swift", "    func syncWithPreferences(", "    private func loadButtonPreferences(",
       "    private func replaySpacesPress(")
insert("file icon", root + "UI/RadialMenu/RadialMenuView.swift", "    var usesFileIcon:")
insert("chip", settings + "RadialMenuVisualCanvas.swift", "    private var chipIcon:", "    private enum Artwork",
       "    private var artwork:", transform=view)
insert("capture", settings + "MouseButtonSettings.swift", "    private var captureRow:",
       "    private var captureInstructions:", transform=view)
insert("payload", editor, "    enum FaviconFetchStatus", "    enum ShortcutMessage", "    private var payloadEditor:",
       "    private func payloadPicker<", "    private func mediaLabel(", "    private var websiteEditor:",
       "    private func faviconResult(", "    private var shortcutEditor:", "    private func setShortcut(",
       transform=view)
Path(sys.argv[1]).write_text(host)
PY

src=Sources/YQUtilities/Services
swiftc -j 1 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$src/MainThreadGate.swift" "$src/MainHandledTap.swift" "$src/SessionActivitySupport.swift" \
    Tests/NowPlayingOpenContract.swift Tests/RadialFilePickerTests.swift \
    Tests/OrbitButtonsRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
