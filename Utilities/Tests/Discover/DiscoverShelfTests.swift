// SPDX-License-Identifier: GPL-3.0-or-later
// Run from the repository root with python3 Utilities/Tests/Discover/test-discover-shelf.py <path-to-DiscoverBuiltIn-declaration.swift>

import AppKit
import UniformTypeIdentifiers

@main
enum DiscoverShelfTests {
    @MainActor static func main() throws {
        let shelf = DiscoverBuiltIn.shelf
        precondition(shelf.id == "shelf" && shelf.title == "File shelf")
        precondition(shelf.symbol == "tray" && NSImage(systemSymbolName: shelf.symbol, accessibilityDescription: nil) != nil)
        precondition(shelf.alternative == "Dropover")
        precondition(shelf.summary == "Hold files in the notch between drags.")
        precondition(shelf.details == "Drop up to 24 files on the notch, then drag items out to another app. The shelf lives in Orbit’s notch.")
        precondition(shelf.enableHint == "Enable adds a shortcut to Shelf. Existing files and tabs stay in place.")
        precondition(shelf.keywords.contains("Moving files") && shelf.keywords.contains("Finder"))
        precondition(shelf.sourcePath == "Sources/Orbit/Island.swift")
        let source = try String(contentsOfFile: shelf.sourcePath, encoding: .utf8)
        precondition(source.contains("struct ShelfView: View"))
        print("PASS File shelf content, search terms, symbol and source")

        #if SHELF_HOST_TESTS
        try checkShelf()
        #endif
    }

    #if SHELF_HOST_TESTS
    @MainActor static func checkShelf() throws {
        let host = ShelfHost()
        let state = host.state
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = (0..<26).map { directory.appendingPathComponent("Shelf #\($0) 星.txt") }
        for file in files { try Data("fixture".utf8).write(to: file) }

        // Schedule an exit before a Finder drop changes the selected tab.
        state.expanded = true
        host.hoverIsland = true
        host.exitNotch()
        guard let pending = host.pendingClose else { preconditionFailure("No pending hover exit") }
        precondition(host.drop([NSItemProvider(object: files[0] as NSURL)]))
        pending.perform()
        pending.cancel()
        precondition(state.tab == .shelf && state.expanded && state.panelMounted)
        waitForFiles { state.files == [files[0]] }
        host.drawerOpen = true
        host.dismissTransientPanels()
        precondition(!host.drawerOpen && state.expanded)
        host.pendingClose = nil
        host.exitNotch()
        precondition(host.pendingClose == nil && state.expanded)
        host.dismissTransientPanels()
        precondition(state.expanded && state.panelMounted)
        print("PASS drop during pending exit, drawer, Finder mouse-down, outside click and pointer exit")

        let outgoing = host.drag(files[0])
        precondition(outgoing.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        host.toggleIsland()
        precondition(!state.expanded)
        state.finishCollapse(state.presentationID)
        precondition(!state.panelMounted && state.files == [files[0]])
        state.select(.awake, reduceMotion: true)
        state.files = []
        precondition(host.drop([outgoing]))
        waitForFiles { state.files == [files[0]] }
        precondition(state.tab == .shelf && state.expanded && state.panelMounted)
        print("PASS caret collapse, native file URL drag out and drop onto collapsed notch")

        // The provider completion is dispatched to the main queue. Closing before it runs
        // should still admit the file and must not reopen the panel.
        precondition(host.drop([NSItemProvider(object: files[1] as NSURL)]))
        host.toggleIsland()
        waitForFiles { state.files == Array(files.prefix(2)) }
        precondition(!state.expanded)
        state.finishCollapse(state.presentationID)
        state.files.removeLast()
        print("PASS caret dismissal while the file provider is loading")

        state.addFiles([files[0], URL(string: "https://example.invalid/path")!,
                        URL(string: "file://remote.invalid/path")!])
        precondition(state.files == [files[0]])
        precondition(host.drop(files.dropFirst().map { NSItemProvider(object: $0 as NSURL) }))
        waitForFiles { state.files.count == 24 }
        let full = state.files
        precondition(full.first == files[0] && Set(full).count == 24 && Set(full).isSubset(of: Set(files.prefix(25))))
        state.addFiles(files)
        precondition(state.files == full && state.expanded)
        host.toggleIsland()
        precondition(!state.expanded && state.files == full)
        host.toggleIsland()
        host.dismissTransientPanels()
        precondition(state.expanded && host.pinnedIsland)
        state.select(.awake, reduceMotion: true)
        host.dismissTransientPanels()
        precondition(!state.expanded)
        print("PASS duplicate and remote rejection, 24-file cap, pinned Shelf and dismissal after switching tabs")
    }

    @MainActor static func waitForFiles(_ done: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(done(), "Timed out waiting for file URL providers")
    }
    #endif
}
