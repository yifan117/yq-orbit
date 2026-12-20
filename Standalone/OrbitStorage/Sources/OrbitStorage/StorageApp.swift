// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import StorageCore

@main
struct StorageApp: App {
    @State private var model = Explorer()

    var body: some Scene {
        Window("Orbit Storage", id: "storage") {
            ExplorerView(model: model)
                .frame(minWidth: 640, minHeight: 490)
                .onDisappear { model.cancel() }
        }
        .defaultSize(width: 780, height: 590)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose Folder…") { model.choose() }.keyboardShortcut("o")
                Button("Rescan") { model.rescan() }.keyboardShortcut("r")
                    .disabled(model.snapshot == nil || model.busy)
            }
            CommandMenu("Go") {
                Button("Back") { model.back() }.keyboardShortcut("[")
                    .disabled(model.listing?.folder.parent == nil || model.busy)
            }
        }
    }
}
