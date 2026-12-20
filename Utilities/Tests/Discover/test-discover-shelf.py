# SPDX-License-Identifier: GPL-3.0-or-later
"""Exercise the actual Mac Shelf callbacks without starting Orbit or touching defaults."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[3]
host = root / "Sources/Orbit"
discover = root / "Utilities/Sources/YQUtilities/Discover"
if len(sys.argv) != 2:
    sys.exit("Usage: python3 test-discover-shelf.py PATH_TO_DISCOVER_BUILTIN_DECLARATION.swift")
contract = Path(sys.argv[1]).resolve()
island = (host / "Island.swift").read_text()
sessions = (host / "Sessions.swift").read_text()
app = (host / "OrbitApp.swift").read_text()


def between(source, start, end):
    first = source.index(start) + len(start)
    return source[first:source.index(end, first)]


def method(source, signature):
    start = source.index("  " + signature)
    return source[start:source.index("\n  }", start) + 4] + "\n"


# Keep the callback bodies unchanged. Replace only unrelated view and window dependencies.
drop = between(island, ".onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in", "\n    }")
drag = between(island.split("struct ShelfView: View {")[1], ".onDrag {", "}")
global_click = between(app, "NSEvent.addGlobalMonitorForEvents(", "})")
assert ".leftMouseDown" in global_click and "self.pointerRegion() == .outside" in global_click
assert "self.dismissTransientPanels()" in global_click
assert "if state.expanded { toggle() }" in island and "self?.toggleIsland()" in app

fixture = """
import SwiftUI
import UniformTypeIdentifiers
struct OrbitUtilities { static let shared = Self(); var bundle: URL? { nil } }
enum NSApp { static let modalWindow: Int? = nil }
enum Tab: String, CaseIterable {
""" + between(sessions, "enum Tab: String, CaseIterable {", "\n}") + """
}
@MainActor final class ShelfState {
  let pinnedActions: [(tab: Tab, tool: String?)] = []
  var tool: String?
  var search = ""
  var preferences: UserDefaults? { nil }
  let requestedSize = CGSize(width: 404, height: 215)
  var bodySize: CGSize { tab.bodySize(requested: requestedSize) }
  var departingTab: Tab?
""" + between(sessions, "@Published private(set) var departingTab: Tab?", "  @Published var notchWidth") + """
  @Published var files = [URL]() {
""" + between(sessions, "@Published var files = [URL]() {", "\n  }") + """
  }
""" + method(sessions, "nonisolated static func isLocalFile(") + method(sessions, "func addFiles(") + """
}
@MainActor final class ShelfHost {
  let state = ShelfState()
  let reduceMotion = true
  var pendingOpen, pendingClose: DispatchWorkItem?
  var hoverIsland = false, pinnedIsland = false, dismissedAtNotch = false, drawerOpen = false
  let notch = (frame: CGRect.zero, visible: true)
  func notchPointer() -> CGPoint { CGPoint(x: -10, y: -10) }
  func rearmHoverIfOutside() {}
  func closeDrawer() { drawerOpen = false }
  func drop(_ providers: [NSItemProvider]) -> Bool {
    let state = self.state
""" + drop + """
  }
  func drag(_ url: URL) -> NSItemProvider {
""" + drag + """
  }
""" + next(line for line in app.splitlines() if "private var shelfOpen:" in line) + "\n"
for signature in ("func exitNotch()", "func toggleIsland()", "func dismissTransientPanels()",
                  "func closePanels()", "private func collapsePanels()"):
    fixture += method(app, signature)
fixture += "}\n"

with tempfile.TemporaryDirectory(prefix="orbit-shelf-") as directory:
    scratch = Path(directory)
    source = scratch / "ShelfHost.swift"
    source.write_text(fixture)
    binary = scratch / "shelf-tests"
    cache = os.getenv("SWIFT_MODULECACHE_PATH", str(scratch / "modules"))
    subprocess.run(["swiftc", "-j", "2", "-parse-as-library", "-D", "SHELF_HOST_TESTS",
                    "-module-cache-path", cache, contract, discover / "DiscoverShelf.swift",
                    Path(__file__).with_name("DiscoverShelfTests.swift").resolve(), source, "-o", binary],
                   check=True, cwd=root)
    subprocess.run([binary], check=True, cwd=root)
