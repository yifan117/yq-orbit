// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@main
@MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private let editor = Editor()
    private var window: NSWindow!

    static func main() {
        if CommandLine.arguments.dropFirst().first == "--version" {
            let bundle = Bundle.main
            let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            print("Orbit Markup " + (version ?? "development"))
            return
        }
        let application = NSApplication.shared
        let delegate = Application()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1020, height: 700),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        window.title = "Orbit Markup"
        window.contentMinSize = NSSize(width: 820, height: 480)
        editor.window = window
        window.contentView = NSHostingView(rootView: Workspace(editor: editor))
        setMenu()
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { editor.discardOK() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        !window.isVisible || editor.discardOK() ? .terminateNow : .terminateCancel
    }

    private func setMenu() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            bar.addItem(item)
            return submenu
        }
        let app = menu("Orbit Markup")
        app.addItem(
            withTitle: "About Orbit Markup",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(
            withTitle: "Hide Orbit Markup", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(
            withTitle: "Quit Orbit Markup", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        )
        let file = menu("File")
        file.addItem(withTitle: "Open Image…", action: #selector(open), keyEquivalent: "o").target = self
        file.addItem(withTitle: "Export Copy…", action: #selector(export), keyEquivalent: "s").target = self
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = menu("Edit")
        edit.addItem(withTitle: "Undo", action: #selector(undo), keyEquivalent: "z").target = self
        edit.addItem(withTitle: "Redo", action: #selector(redo), keyEquivalent: "Z").target = self
        edit.addItem(.separator())
        for (name, action, key) in [
            ("Cut", #selector(NSText.cut(_:)), "x"),
            ("Copy", #selector(NSText.copy(_:)), "c"),
            ("Paste", #selector(NSText.paste(_:)), "v"),
            ("Select All", #selector(NSText.selectAll(_:)), "a"),
        ] {
            edit.addItem(withTitle: name, action: action, keyEquivalent: key)
        }
        let view = menu("View")
        view.addItem(withTitle: "Zoom In", action: #selector(zoomIn), keyEquivalent: "=").target = self
        view.addItem(withTitle: "Zoom Out", action: #selector(zoomOut), keyEquivalent: "-").target = self
        view.addItem(withTitle: "Fit to Window", action: #selector(fit), keyEquivalent: "0").target = self
        NSApp.mainMenu = bar
    }

    @objc private func open() { editor.choose() }
    @objc private func export() { editor.save() }
    @objc private func undo() { editor.undo() }
    @objc private func redo() { editor.redo() }
    @objc private func zoomIn() { editor.zoomIn() }
    @objc private func zoomOut() { editor.zoomOut() }
    @objc private func fit() { editor.fit() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard !editor.busy, window?.attachedSheet == nil else { return false }
        switch menuItem.action {
        case #selector(open): return true
        case #selector(undo): return editor.history.canUndo
        case #selector(redo): return editor.history.canRedo
        default: return editor.file != nil
        }
    }
}
