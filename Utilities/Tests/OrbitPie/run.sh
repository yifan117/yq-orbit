#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-pie.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"

python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

src = "Sources/YQUtilities/"
services = src + "Services/"
radial = services + "RadialMenu/"
model = radial + "RadialMenuSupport.swift"
player = radial + "RadialNowPlayingService.swift"
mouse = services + "MouseNavigation/MouseNavigation"
focus = services + "FocusFollowsMouse/FocusFollowsMouseService.swift"
wheel = services + "ScrollWheelSupport.swift"
view = src + "UI/RadialMenu/RadialMenuView.swift"
canvas = src + "UI/Settings/RadialMenuVisualCanvas.swift"
settings = src + "UI/Settings/RadialMenuSettings.swift"

def read(file, *prefixes):
    return "".join(declaration(file, p) for p in prefixes)

def methods(file, names):
    return read(file, *("    private func " + n + "(" for n in names.split()))

def views(file, *prefixes):
    return read(file, *prefixes).replace("    private var", "    @ViewBuilder private var", 1)

host = "\n".join(p.read_text() for p in sorted(Path("Tests/OrbitPie").glob("*.swift")))
def insert(name, body):
    global host
    marker = "// Insert " + name + "\n"
    assert host.count(marker) == 1, marker
    host = host.replace(marker, body + "\n")

insert("models", read("Tests/TestSuite.swift", "final class TestSuite")
       + read(model, "enum RadialMenuMediaKey:", "struct RadialNowPlayingSnapshot:",
              "enum RadialNowPlayingState:", "enum RadialNowPlayingSupport {")
       + read(wheel, "enum ScrollHorizontalModifier:", "enum ScrollWheelAxis {",
              "struct ScrollWheelAxisDelta:", "private extension ScrollWheelAxis {")
       + "extension ScrollWheelAxisDelta {\n" + read(wheel, "    init(_ event: CGEvent, axis:") + "}\n"
       + "enum ScrollWheelSupport {}\n" + declaration(wheel, "extension ScrollWheelSupport {", scope="/// Hold a key while rolling"))
insert("speed", declaration(wheel, "    init(isAvailable:", scope="struct ScrollSpeedPreferences {")
       + read(wheel, "    func matchingModifier("))
insert("open", read(player, "    static func runningApplication(", "    static func playerApplication(",
                    "    static func open("))
insert("monitors", methods(player, "installMonitors removeMonitors"))
insert("icon", read(model, "    enum FaviconError:", "    static func faviconURL(", "    static func fetchFavicon(",
                    "    private static func iconResult("))
insert("urls", read(model, "    static func normalizedURL(", "    private static func hasExplicitScheme(",
                    "    static func profile(using"))
item, sep, _ = read(model, "struct RadialMenuItem:").partition("    var tool:")
assert sep
insert("item", item + "#sourceLocation()\n" + read(model, "    var mediaKey:") + "}\n")
insert("labels", read(view, "    func displayName(_ text:", "    private func mediaTitle("))
insert("disc", views(view, "    private var discMaterial:", "    private var glassTintOpacity:",
                     "    private var materialDisc:"))
insert("hub", views(canvas, "    private var hubContent:", "    private enum HubMode:",
                     "    private var hubMode:") + methods(canvas, "hubIcon hubTitle"))
insert("conflicts", methods(settings, "shortcutConflictTitle commandBarConflictTitle"))
insert("keys", read(mouse + "Keys.swift", "    struct Shortcut:", "    private static func shortcut(of "))
insert("menu", read(mouse + "Service.swift", "    private enum MenuPressOutcome", "    private struct MenuSearch")
       + methods(mouse + "Service.swift", "pressMenuItem searchMenu scheduleWebHandlerRefresh canRefreshWebHandlers lookupWebHandlers"))
insert("element", read(mouse + "PanelMonitor.swift", "        func element(_ name:"))
insert("keyboard", read(services + "SuperKey/SuperKeyService.swift", "    private static func hasKeyboardService("))
insert("focus", methods(focus, "focusFromDesktop acceptsDesktopFocus"))
Path(sys.argv[1]).write_text(host)
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target "$(uname -m)-apple-macosx14.0" \
    Sources/YQUtilities/Services/MouseNavigation/MouseNavigationSupport.swift \
    Tests/NowPlayingOpenContract.swift Tests/OrbitPieRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check"
