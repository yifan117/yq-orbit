// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

// Test only the views in our own NSHostingView and their attached AppKit sheets.
// No global event posting, external process control or alert substitutions.
@MainActor
final class InstallerUITests {
    let window: NSWindow
    let services: [DiscoverInstaller]

    init(window: NSWindow, services: [DiscoverInstaller]) {
        self.window = window
        self.services = services
    }

    struct Failure: Error { let reason: String }

    func wait(_ description: String, until condition: () -> Bool) async throws {
        for _ in 0..<160 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Window:", labels(window), "Sheet:", window.attachedSheet.map(labels) ?? [])
        throw Failure(reason: description)
    }

    func elements(_ view: NSObject, depth: Int = 0) -> [NSObject] {
        guard depth < 32 else { return [] }
        let children = value(view, "accessibilityChildren") as? [NSObject] ?? []
        return [view] + children.flatMap { elements($0, depth: depth + 1) }
    }

    func value(_ object: NSObject, _ name: String) -> AnyObject? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    func strings(_ item: NSObject) -> [String] {
        ["accessibilityTitle", "accessibilityLabel", "accessibilityValue"].compactMap {
            let result = value(item, $0)
            return (result as? NSAttributedString)?.string ?? (result as? String)
        }
    }

    func labels(_ panel: NSWindow) -> [String] {
        elements(panel.contentView!).flatMap(strings)
    }

    func press(_ title: String, in panel: NSWindow) async throws {
        var button: NSObject?
        try await wait("enabled button " + title) {
            button = elements(panel.contentView!).first {
                strings($0).contains(title) && ($0 as AnyObject).isAccessibilityEnabled?() == true
            }
            return button != nil
        }
        guard let button else { throw Failure(reason: title) }
        print("PRESS", title)
        if let native = (button as? NSButton) ?? ((button as? NSCell)?.controlView as? NSButton) {
            print("NATIVE", native.title, native.tag)
            native.performClick(nil)
        } else if (button as AnyObject).accessibilityPerformPress?() != true {
            throw Failure(reason: "control rejected " + title)
        }
        try await Task.sleep(for: .milliseconds(100))
    }

    func sheet(_ message: String, _ choice: String) async throws {
        try await wait("sheet " + message) {
            guard let sheet = window.attachedSheet, sheet.isVisible else { return false }
            return labels(sheet).contains { $0.contains(message) }
        }
        try await Task.sleep(for: .milliseconds(400))
        guard let panel = window.attachedSheet else { throw Failure(reason: message) }
        let text = labels(panel)
        print("SHEET", text)
        if let failure = DiscoverFailure(rawValue: message) {
            let shouldRetry = [DiscoverFailure.transfer, .space, .permission, .running, .busy, .launch].contains(failure)
            guard text.contains("Retry") == shouldRetry else { throw Failure(reason: "retry policy for " + message) }
        }
        try await press(choice, in: panel)
        try await wait("dismiss " + message) { window.attachedSheet !== panel }
        try await Task.sleep(for: .milliseconds(350))
        print("Row:", labels(window).dropFirst(6).dropLast(2))
    }

    func uninstall(_ name: String, choice: String) async throws {
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                             object: nil, queue: .main) { note in
            guard let menu = note.object as? NSMenu else { return }
            MainActor.assumeIsolated {
                print("MENU", menu.items.map { $0.title })
                menu.perform(#selector(NSMenu.chooseFixtureItem), with: nil, afterDelay: 0.25, inModes: [.eventTracking])
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try await press("Manage " + name, in: window)
        try await sheet("Uninstall " + name + "?", choice)
    }

    func mount(_ installer: DiscoverInstaller, expecting button: String) async throws {
        let store = DiscoverInstallStore(installer: installer)
        window.contentView = NSHostingView(rootView: InstallerQA.FixtureRow(store: store, selected: .constant(0)))
        do { try await wait(button) { labels(window).contains(button) } }
        catch {
            print("Store", store.installed, "releases", store.catalogue?.releases.map { $0.version } ?? [])
            print("Disk", try FileManager.default.contentsOfDirectory(atPath: installer.applications.path))
            for app in DiscoverApp.allCases { print(app.name, try installer.installed(app) as Any) }
            throw error
        }
    }

    func open(_ app: DiscoverApp, failsOnce: Bool = false) async throws {
        let marker = InstallerQA.root.appendingPathComponent("opened")
        if FileManager.default.fileExists(atPath: marker.path) { try FileManager.default.removeItem(at: marker) }
        try await press("Open " + app.name, in: window)
        if failsOnce { try await sheet(DiscoverFailure.launch.rawValue, "Retry") }
        let path = InstallerQA.apps.appendingPathComponent(app.filename).path
        try await wait("launch " + path) { (try? String(contentsOf: marker, encoding: .utf8)) == path }
        try await wait("Open after launch") { labels(window).contains("Open " + app.name) }
        print("PASS Open targeted", app.filename)
    }

    func exercise(_ app: DiscoverApp) async throws {
        let install = "Install " + app.name
        let update = "Update " + app.name + " to 1.2"
        let manage = "Manage " + app.name
        let target = InstallerQA.apps.appendingPathComponent(app.filename)
        let service = services[0]
        let document = InstallerQA.root.appendingPathComponent(app.rawValue + ".txt")
        try Data("sentinel".utf8).write(to: document)
        try await mount(service, expecting: install)
        try await press(install, in: window)
        try await sheet(install + "?", "Cancel")
        try InstallerQA.expect(try service.installed(app) == nil, "decline install")
        try await press(install, in: window)
        try await sheet(install + "?", "Install")
        try await press("Cancel", in: window)
        try await wait("cancel download") { labels(window).contains(install) }
        try InstallerQA.expect(try service.installed(app) == nil && InstallerQA.clean(), "cancel download")

        try await mount(services[4], expecting: install)
        try await press(install, in: window)
        try await sheet(install + "?", "Install")
        try await sheet(DiscoverFailure.digest.rawValue, "Close")
        try InstallerQA.expect(try service.installed(app) == nil && InstallerQA.clean(), "reject corrupt package")

        for failure in [DiscoverFailure.space, .permission, .occupied, .publisher, .running] {
            var blocked = service
            switch failure {
            case .space: blocked.space = { _ in 0 }
            case .permission: blocked.space = { _ in throw CocoaError(.fileWriteNoPermission) }
            case .occupied: blocked.duplicate = { _, _ in true }
            case .publisher:
                blocked.signature = { try DiscoverTrust.checkSignature($0, app: $1, team: "TESTTEAM01") }
            case .running: blocked.running = { _ in true }
            default: throw Failure(reason: "unexpected scenario")
            }
            try await mount(blocked, expecting: install)
            try await press(install, in: window)
            try await sheet(install + "?", "Install")
            try await sheet(failure.rawValue, "Close")
            try InstallerQA.expect(try service.installed(app) == nil && InstallerQA.clean(), "clean rejection and retry policy " + String(describing: failure))
        }

        let transport = InstallerQA.RetryTransport()
        var offline = service
        offline.fetch = { url, limit in
            let data = try await service.fetch(url, limit)
            if url == service.catalogueURL { return data }
            return try await transport.download(data, error: .transfer)
        }
        try await mount(offline, expecting: install)
        try await press(install, in: window)
        try await sheet(install + "?", "Install")
        try await sheet(DiscoverFailure.transfer.rawValue, "Retry")
        try await wait("installed") { labels(window).contains(manage) }
        guard let old = try service.installed(app), old.build == 1,
              DiscoverTrust.attribute(target, DiscoverTrust.quarantine) != nil else { throw Failure(reason: install) }
        print("PASS retry installed quarantined", app.filename)
        try await open(app)

        try await mount(services[3], expecting: update)
        try await press(update, in: window)
        try await sheet("Update " + app.name + "?", "Update")
        try await sheet(DiscoverFailure.policy.rawValue, "Close")
        try InstallerQA.expect(try service.installed(app) == old && InstallerQA.clean(), "restore previous inode")
        try await mount(services[1], expecting: update)
        try await press(update, in: window)
        try await sheet("Update " + app.name + "?", "Cancel")
        try InstallerQA.expect(try service.installed(app) == old, "decline update")
        try await press(update, in: window)
        try await sheet("Update " + app.name + "?", "Update")
        try await press("Cancel", in: window)
        try await wait("cancel update") { labels(window).contains(update) }
        try InstallerQA.expect(try service.installed(app) == old && InstallerQA.clean(), "cancel active update")
        try await press(update, in: window)
        try await sheet("Update " + app.name + "?", "Update")
        try await wait("updated") { labels(window).contains(manage) && !labels(window).contains(update) }
        try InstallerQA.expect(try service.installed(app)?.build == 2, "update to build 2")
        var launchFailure = services[1]
        let launcher = services[1].launch
        let failOnce = InstallerQA.RetryTransport()
        launchFailure.launch = { url in
            _ = try await failOnce.download(Data(), error: .launch)
            try await launcher(url)
        }
        try await mount(launchFailure, expecting: manage)
        try await open(app, failsOnce: true)
        try await uninstall(app.name, choice: "Cancel")
        try InstallerQA.expect(try service.installed(app)?.build == 2 && labels(window).contains(manage),
                               "decline uninstall preserves management label")
        var denied = services[1]
        denied.trash = { _ in throw CocoaError(.fileWriteNoPermission) }
        try await mount(denied, expecting: manage)
        try await uninstall(app.name, choice: "Move to Bin")
        try await sheet(DiscoverFailure.permission.rawValue, "Close")
        try InstallerQA.expect(try service.installed(app)?.build == 2, "refused removal retains app")
        try await mount(services[1], expecting: manage)
        try await uninstall(app.name, choice: "Move to Bin")
        try await wait("uninstall") { labels(window).contains(install) }
        let bin = try FileManager.default.contentsOfDirectory(at: InstallerQA.root.appendingPathComponent("Bin"),
                                                              includingPropertiesForKeys: nil)
        try InstallerQA.expect(try service.installed(app) == nil && InstallerQA.clean() &&
                               bin.contains { (try? DiscoverIdentity.read($0, app: app))?.build == 2 } &&
                               Data(contentsOf: document) == Data("sentinel".utf8), "scoped uninstall " + app.name)
    }

    func bothApps() async throws {
        let service = services[0]
        try await mount(service, expecting: "Install Orbit Storage")
        for app in DiscoverApp.allCases {
            try await press("Install " + app.name, in: window)
            try await sheet("Install " + app.name + "?", "Install")
            let other = app == .storage ? "Install Orbit Markup" : "Open Orbit Storage"
            let blocked = elements(window.contentView!).contains {
                strings($0).contains(other) && ($0 as AnyObject).isAccessibilityEnabled?() == false
            }
            try InstallerQA.expect(blocked, "other row disabled during download")
            try await wait("Manage " + app.name) { labels(window).contains("Manage " + app.name) }
        }
        guard let markup = try service.installed(.markup) else { throw Failure(reason: "both apps") }
        try await uninstall("Orbit Storage", choice: "Move to Bin")
        try await wait("Storage removed") { labels(window).contains("Install Orbit Storage") }
        try InstallerQA.expect(try service.installed(.markup) == markup &&
                               labels(window).contains("Open Orbit Markup"), "second installed app preserved")
        try await open(.markup)
        try await uninstall("Orbit Markup", choice: "Move to Bin")
        try await wait("Markup removed") { labels(window).contains("Install Orbit Markup") }
        try InstallerQA.expect(try FileManager.default.contentsOfDirectory(atPath: InstallerQA.apps.path).isEmpty,
                               "no leftover bundles or staging folders")
    }

    func run() async throws {
        setbuf(stdout, nil)
        // Ask SwiftUI to construct the accessibility tree for this test process only.
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXEnhancedUserInterface"))
        NSApp.accessibilitySetValue(true, forAttribute: .init(rawValue: "AXManualAccessibility"))
        try await Task.sleep(for: .milliseconds(500))
        try await bothApps()
        for app in DiscoverApp.allCases { try await exercise(app) }
    }
}

private extension NSMenu {
    @objc func chooseFixtureItem() {
        let index = indexOfItem(withTitle: "Uninstall…")
        cancelTracking()
        if index >= 0 { performActionForItem(at: index) }
    }
}
