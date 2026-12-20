// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import SwiftUI

@main
struct InstallerQA {
    actor RetryTransport {
        private var first = true
        func download(_ data: Data, error: DiscoverFailure) throws -> Data {
            if first {
                first = false
                throw error
            }
            return data
        }
    }

    static let fm = FileManager.default
    static let key = Curve25519.Signing.PrivateKey()
    static let encoder = JSONEncoder()
    static let host = "https://getorbitmac.com/"
    static let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
    static let apps = root.appendingPathComponent("Applications", isDirectory: true)
    static let storage = apps.appendingPathComponent("Orbit Storage.app", isDirectory: true)
    static var count = 0

    static func expect(_ test: Bool, _ name: String) throws {
        guard test else { throw NSError(domain: name, code: 1) }
        print("PASS", name)
        count += 1
    }

    static func rejects(_ error: DiscoverFailure, _ name: String, _ body: () async throws -> Void) async throws {
        do { try await body() }
        catch let actual as DiscoverFailure {
            try expect(actual == error, "\(name) (got \(actual))")
            return
        }
        try expect(false, name)
    }

    static func package(_ name: String) throws -> Data {
        let app = root.appendingPathComponent(name + ".app")
        let files = try fm.subpathsOfDirectory(atPath: app.path).compactMap { path -> DiscoverPackage.File? in
            let url = app.appendingPathComponent(path)
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
            return .init(path: path, contents: try Data(contentsOf: url))
        }
        return try encoder.encode(DiscoverPackage(files: files))
    }

    static func release(_ bytes: Data, app: DiscoverApp = .storage, build: Int = 1,
                        url: String = host + "qa", os: String = "14.0",
                        arch: String = "arm64") -> DiscoverRelease {
        .init(app: app, bundleID: app.bundleID, version: "1.\(build)", build: build, minimumOS: os,
              architecture: arch, url: URL(string: url)!, bytes: bytes.count,
              sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
    }

    static func envelope(_ releases: [DiscoverRelease], expires: Int64 = 4_000_000_000) throws -> Data {
        let payload = try encoder.encode(DiscoverCatalogue.Payload(expires: expires, releases: releases))
        return try encoder.encode(DiscoverCatalogue.Envelope(payload: payload, signature: key.signature(for: payload)))
    }

    static func decode(_ data: Data) throws -> DiscoverCatalogue {
        try DiscoverCatalogue.read(data, key: key.publicKey.rawRepresentation)
    }

    static func fixture(_ bytes: Data, _ release: DiscoverRelease) throws -> DiscoverInstaller {
        let data = try envelope([release])
        return DiscoverInstaller(
            applications: apps, catalogueURL: URL(string: host + "test-catalogue"),
            publicKey: key.publicKey.rawRepresentation,
            fetch: { url, _ in url == release.url ? bytes : data },
            signature: { url, _ in
                try DiscoverTrust.verifyCode(url, requirements: [])
            },
            assess: { _ in }, space: { _ in 1_000_000_000 },
            duplicate: { _, _ in false }, running: { _ in false },
            launch: { url in
                guard url.path == storage.path else { throw DiscoverFailure.launch }
                try Data(url.path.utf8).write(to: root.appendingPathComponent("opened"))
            },
            trash: { url in
                guard url.deletingLastPathComponent().path == apps.path else { throw DiscoverFailure.permission }
                try fm.moveItem(at: url, to: root.appendingPathComponent("Bin").appendingPathComponent(url.lastPathComponent))
            }
        )
    }

    static func clean() throws -> Bool {
        try !fm.contentsOfDirectory(atPath: apps.path).contains { $0.hasPrefix(".Orbit-Discover-") }
    }

    static func main() async {
        guard CommandLine.arguments.count >= 2,
              root.lastPathComponent.hasPrefix("OrbitDiscoverQA."),
              root.deletingLastPathComponent().lastPathComponent == "installer-ui",
              fm.fileExists(atPath: root.appendingPathComponent("Fixture").path) else { exit(2) }
        do {
            if ["--ui", "--ui-test"].contains(CommandLine.arguments.last ?? "") {
                try showControls()
                return
            }
            try await run()
            print("PASS \(count) checks")
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    @MainActor static func showControls() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 600, height: 280),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Discover · isolated test"
        window.isReleasedWhenClosed = false
        let testing = CommandLine.arguments.last == "--ui-test"
        let services = try (0...4).map { mode -> DiscoverInstaller in
            let build = [1, 2, 1, 2, 1][mode]
            let storageBytes = try package("Storage" + String(build))
            let markupBytes = try package("Markup" + String(build))
            let storageEntry = release(storageBytes, build: build)
            let markupEntry = release(markupBytes, app: .markup, build: build, url: host + "markup")
            let signed = try envelope([storageEntry, markupEntry])
            let transport = RetryTransport()
            var source = try fixture(storageBytes, storageEntry)
            source.fetch = { url, _ in
                if url == URL(string: host + "test-catalogue") { return signed }
                try await Task.sleep(for: testing ? .milliseconds(800) : .seconds(3))
                let bytes = url == storageEntry.url ? storageBytes : markupBytes
                if mode == 2 { return try await transport.download(bytes, error: .transfer) }
                if mode == 4 { return Data(count: bytes.count) }
                return bytes
            }
            if mode == 3 {
                source.assess = { url in
                    if url.deletingLastPathComponent().path == apps.path,
                       let app = DiscoverApp.allCases.first(where: { $0.filename == url.lastPathComponent }),
                       try DiscoverIdentity.read(url, app: app).build == 2 { throw DiscoverFailure.policy }
                }
            }
            source.launch = { url in
                guard url.deletingLastPathComponent().path == apps.path else { throw DiscoverFailure.launch }
                try Data(url.path.utf8).write(to: root.appendingPathComponent("opened"))
            }
            source.trash = { url in
                guard url.deletingLastPathComponent().path == apps.path else { throw DiscoverFailure.permission }
                try fm.moveItem(at: url, to: root.appendingPathComponent("Bin/" + UUID().uuidString + ".app"))
            }
            return source
        }
        window.contentView = NSHostingView(rootView: FixturePanel(services: services))
        window.center()
        window.makeKeyAndOrderFront(nil)
        if testing {
            Task { @MainActor in
                do {
                    try await InstallerUITests(window: window, services: services).run()
                    print("PASS native UI tests")
                    exit(0)
                } catch {
                    print("FAIL native UI", error)
                    exit(1)
                }
            }
        } else {
            app.activate(ignoringOtherApps: true)
        }
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                               object: window, queue: .main) { _ in
            NSApplication.shared.terminate(nil)
        }
        withExtendedLifetime(observer) { app.run() }
    }

    @MainActor struct FixturePanel: View {
        let services: [DiscoverInstaller]
        @State private var selected = 0
        @StateObject private var initial: DiscoverInstallStore
        @State private var alternative: DiscoverInstallStore?

        init(services: [DiscoverInstaller]) {
            self.services = services
            _initial = StateObject(wrappedValue: DiscoverInstallStore(installer: services[0]))
        }

        var body: some View {
            FixtureRow(store: alternative ?? initial, selected: $selected)
                .onChange(of: selected) {
                    alternative = DiscoverInstallStore(installer: services[selected])
                }
        }
    }

    @MainActor struct FixtureRow: View {
        @ObservedObject var store: DiscoverInstallStore
        @Binding var selected: Int

        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                Picker("Fixture", selection: $selected) {
                    Text("Build 1").tag(0)
                    Text("Build 2").tag(1)
                    Text("Offline once").tag(2)
                    Text("Rollback").tag(3)
                    Text("Corrupt").tag(4)
                }.pickerStyle(.segmented).disabled(store.active != nil)
                ForEach(DiscoverApp.allCases, id: \.rawValue) { app in
                    HStack {
                        Text(app.name).bold()
                        Spacer()
                        DiscoverInstallControl(appID: app.rawValue, store: store)
                    }
                }
                Text("Temporary folder only. Open records the launch path. Uninstall moves the fixture to a local test Bin.")
                    .font(.caption)
                Text(root.path).font(.caption.monospaced()).textSelection(.enabled)
            }.padding(24)
        }
    }

    @MainActor static func run() async throws {
        let first = try package("Storage1")
        let second = try package("Storage2")
        let other = try package("Markup1")
        let stock = DiscoverInstaller.production()
        try expect(try await stock.catalogue() == nil, "no production configuration in test runner")
        let v1 = release(first)
        let v2 = release(second, build: 2)
        let current = try decode(envelope([v1]))
        try await rejects(.metadata, "tampered signed metadata") {
            let original = try JSONDecoder().decode(DiscoverCatalogue.Envelope.self, from: envelope([v1]))
            let tampered = try DiscoverCatalogue.Envelope(payload: encoder.encode(DiscoverCatalogue.Payload(expires: 4_000_000_000, releases: [v2])),
                                                           signature: original.signature)
            _ = try decode(encoder.encode(tampered))
        }
        let install = DiscoverInstaller.Request(action: .install, app: .storage, installed: nil, catalogue: current)
        let service = try fixture(first, v1)
        let foreignKey = Curve25519.Signing.PrivateKey()
        let foreignPayload = try encoder.encode(DiscoverCatalogue.Payload(expires: 4_000_000_000, releases: [v1]))
        let foreignEnvelope = try encoder.encode(DiscoverCatalogue.Envelope(payload: foreignPayload, signature: foreignKey.signature(for: foreignPayload)))
        let foreign = try DiscoverCatalogue.read(foreignEnvelope, key: foreignKey.publicKey.rawRepresentation)
        try await rejects(.unavailable, "catalogue verified against another key") {
            try await service.perform(.init(action: .install, app: .storage, installed: nil, catalogue: foreign)) { _ in }
        }
        try expect(try await service.catalogue()?.releases == [v1], "verified catalogue")
        try await rejects(.metadata, "different signing key") {
            _ = try DiscoverCatalogue.read(envelope([v1]), key: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        }
        try await rejects(.metadata, "invalid envelope") { _ = try decode(Data("{}".utf8)) }
        try await rejects(.metadata, "expired") { _ = try decode(envelope([v1], expires: 5)) }
        try await rejects(.metadata, "duplicate entry") { _ = try decode(envelope([v1, v1])) }
        for url in ["http://getorbitmac.com/qa", "https://getorbitmac.com.example.org/qa",
                    "https://getorbitmac.com@localhost/qa", host + "../qa", host + "%2Fqa", "file:///tmp/qa"] {
            try await rejects(.metadata, "rejected origin or path \(url)") { _ = try decode(envelope([release(first, url: url)])) }
        }
        let document = root.appendingPathComponent("Document.txt")
        try Data("keep".utf8).write(to: document)
        try fm.createSymbolicLink(at: storage, withDestinationURL: document)
        try await rejects(.occupied, "symlink in destination") { try await service.perform(install) { _ in } }
        try fm.removeItem(at: storage)
        try fm.copyItem(at: root.appendingPathComponent("Storage1.app"), to: storage)
        try await rejects(.occupied, "existing unmanaged copy") { try await service.perform(install) { _ in } }
        try fm.removeItem(at: storage)
        try fm.createSymbolicLink(at: root.appendingPathComponent("Alias"), withDestinationURL: apps)
        let alias = DiscoverInstaller(applications: root.appendingPathComponent("Alias"), catalogueURL: nil,
                                      publicKey: service.publicKey, fetch: service.fetch, signature: service.signature,
                                      assess: service.assess, space: service.space, duplicate: service.duplicate,
                                      running: service.running, launch: service.launch, trash: service.trash)
        try await rejects(.permission, "symlink Applications") { try await alias.perform(install) { _ in } }

        func fails(_ expected: DiscoverFailure, _ name: String, _ change: (inout DiscoverInstaller) -> Void) async throws {
            var test = service
            change(&test)
            try await rejects(expected, name) { try await test.perform(install) { _ in } }
            try expect(try clean() && !fm.fileExists(atPath: storage.path), "\(name) cleanup")
        }
        try await fails(.transfer, "offline") { $0.fetch = { _, _ in throw URLError(.notConnectedToInternet) } }
        try await fails(.transfer, "interrupted") { $0.fetch = { _, _ in Data(first.dropLast()) } }
        try await fails(.digest, "wrong digest") { $0.fetch = { _, _ in Data(count: first.count) } }
        try await fails(.space, "low space") { $0.space = { _ in 1 } }
        try await fails(.permission, "write denied") { $0.space = { _ in throw CocoaError(.fileWriteNoPermission) } }
        try await fails(.occupied, "other registered app") { $0.duplicate = { _, _ in true } }
        try await fails(.publisher, "production rejects ad hoc") {
            $0.signature = { try DiscoverTrust.checkSignature($0, app: $1, team: "TESTTEAM01") }
        }
        try await fails(.policy, "Gatekeeper denied") { $0.assess = { _ in throw DiscoverFailure.policy } }
        try await fails(.policy, "post-install rollback") {
            $0.assess = { if $0.path == storage.path { throw DiscoverFailure.policy } }
        }

        func badPackage(_ data: Data, _ release: DiscoverRelease, _ reason: DiscoverFailure, _ name: String) async throws {
            let installer = try fixture(data, release)
            let request = try DiscoverInstaller.Request(action: .install, app: .storage, installed: nil,
                                                       catalogue: decode(envelope([release])))
            try await rejects(reason, name) { try await installer.perform(request) { _ in } }
            try expect(try clean() && !fm.fileExists(atPath: storage.path), "\(name) cleanup")
        }
        let files = try JSONDecoder().decode(DiscoverPackage.self, from: first).files
        let badBinary = try encoder.encode(DiscoverPackage(files: files.map {
            $0.path.hasPrefix("Contents/MacOS/") ? .init(path: $0.path, contents: Data("invalid".utf8)) : $0
        }))
        try await badPackage(badBinary, release(badBinary), .incompatible, "malformed executable")
        try await badPackage(other, release(other), .identity, "wrong bundle")
        try await badPackage(first, release(first, build: 2), .identity, "wrong version")
        try await badPackage(first, release(first, os: "999.0"), .incompatible, "future macOS")
        try await badPackage(first, release(first, arch: "x86_64"), .incompatible, "wrong architecture")
        for path in ["/tmp/out", "Contents/../../Document.txt", "Contents//file", "Contents/a\\b", "Contents/./bad"] {
            let data = try encoder.encode(DiscoverPackage(files: [.init(path: path, contents: Data())]))
            try await badPackage(data, release(data), .archive, path)
        }
        let file = DiscoverPackage.File(path: "Contents/Info.plist", contents: Data())
        let repeated = try encoder.encode(DiscoverPackage(files: [file, file]))
        try await badPackage(repeated, release(repeated), .archive, "duplicate path")
        let unsigned = try JSONDecoder().decode(DiscoverPackage.self, from: first)
        let altered = try encoder.encode(DiscoverPackage(files: unsigned.files.filter { !$0.path.contains("_CodeSignature") }))
        try await badPackage(altered, release(altered), .publisher, "damaged code signature")

        for cause in [DiscoverFailure.transfer, .space, .permission, .busy, .running] {
            let transport = RetryTransport()
            var flaky = service
            flaky.fetch = { url, limit in
                if url == v1.url { return try await transport.download(first, error: cause) }
                return try await service.fetch(url, limit)
            }
            let state = DiscoverInstallStore(installer: flaky)
            for _ in 0..<300 where !state.isAvailable("storage") { try await Task.sleep(for: .milliseconds(10)) }
            state.start(install)
            for _ in 0..<300 where state.active != nil { try await Task.sleep(for: .milliseconds(10)) }
            try expect(state.errors[.storage] == cause && !state.isInstalled("storage"), "retry offered after \(cause)")
            guard let retry = state.retryRequest(.storage) else { throw DiscoverFailure.changed }
            state.start(retry)
            for _ in 0..<500 where state.active != nil { try await Task.sleep(for: .milliseconds(10)) }
            try expect(state.isInstalled("storage") && state.errors.isEmpty, "retry succeeded after \(cause)")
            try fm.removeItem(at: storage)
        }
        let store = DiscoverInstallStore(installer: service)
        for _ in 0..<200 where !store.isAvailable("storage") { try await Task.sleep(for: .milliseconds(10)) }
        try expect(store.isAvailable("storage") && !store.isAvailable("markup") && !store.isAvailable("unknown"),
                   "availability from signed entry only")
        var slow = service
        slow.fetch = { _, _ in try await Task.sleep(for: .seconds(30)); return first }
        let suspended = slow
        let downloading = Task { try await suspended.perform(install) { _ in } }
        try await Task.sleep(for: .milliseconds(200))
        try await rejects(.busy, "concurrent operation blocked") { try await service.perform(install) { _ in } }
        downloading.cancel()
        do { try await downloading.value; try expect(false, "cancel") } catch is CancellationError {}
        try expect(try clean() && !fm.fileExists(atPath: storage.path), "cancelled transfer")
        let staged = Task {
            try await service.perform(install) { phase in
                if phase == .finishing { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { try await staged.value; try expect(false, "cancel") } catch is CancellationError {}
        try expect(try clean() && !fm.fileExists(atPath: storage.path), "cancel at commit boundary")
        store.start(install)
        store.start(install)
        for _ in 0..<500 where store.active != nil { try await Task.sleep(for: .milliseconds(10)) }
        try expect(store.isInstalled("storage") && store.errors.isEmpty, "retry install and double click \(store.errors)")
        guard let old = try service.installed(.storage) else { throw DiscoverFailure.changed }
        try expect(old.build == 1 && DiscoverTrust.attribute(storage, DiscoverTrust.quarantine) != nil, "installed and quarantined")
        let physical = Array("/private/tmp/Orbit Storage.app".utf8)
        let shortPath = URL(fileURLWithPath: "/tmp/Orbit Storage.app", isDirectory: true)
        try expect(DiscoverInstaller.matchesMountSource(physical, expected: shortPath), "physical launch path matches /tmp")
        try expect(!DiscoverInstaller.matchesMountSource(physical, expected: shortPath.appendingPathExtension("old")),
                   "similar launch path rejected")
        try expect(!DiscoverInstaller.matchesMountSource(physical, expected: storage), "same name in another directory rejected")
        try expect(DiscoverInstaller.openedTarget(storage, expected: storage), "exact launch target accepted")
        try expect(!DiscoverInstaller.openedTarget(nil, expected: storage), "missing launch target rejected")
        try expect(!DiscoverInstaller.openedTarget(root.appendingPathComponent("Storage1.app"), expected: storage),
                   "another copy of the same bundle rejected")
        try expect(!DiscoverInstaller.openedTarget(URL(string: "https://example.invalid"), expected: storage),
                   "non-file launch target rejected")
        var finder = [UInt8](repeating: 0, count: 32)
        finder[8] = 0x20
        func markFinder(_ url: URL) throws {
            try expect(setxattr(url.path, "com.apple.FinderInfo", finder, finder.count, 0, XATTR_NOFOLLOW) == 0,
                       "set Finder metadata on fixture")
        }
        try markFinder(storage)
        try expect(try service.installed(.storage) == old, "launched bundle remains managed")
        try await rejects(.publisher, "wrong identifier still rejected after launch") {
            try DiscoverTrust.verifyCode(storage, requirements: ["-R=identifier wrong.identifier"])
        }
        let nested = storage.appendingPathComponent("Contents/Info.plist")
        try markFinder(nested)
        try await rejects(.publisher, "nested Finder information") { _ = try service.installed(.storage) }
        try expect(removexattr(nested.path, "com.apple.FinderInfo", XATTR_NOFOLLOW) == 0, "clear nested fixture flag")
        finder[8] = 0x24
        try markFinder(storage)
        try await rejects(.publisher, "unexpected Finder flags") { _ = try service.installed(.storage) }
        finder[8] = 0x20
        try markFinder(storage)
        let resourceFork = "com.apple.ResourceFork"
        try expect(setxattr(nested.path, resourceFork, finder, finder.count, 0, XATTR_NOFOLLOW) == 0,
                   "write resource fork on fixture")
        try await rejects(.publisher, "resource fork after launch") { _ = try service.installed(.storage) }
        try expect(removexattr(nested.path, resourceFork, XATTR_NOFOLLOW) == 0, "clear fixture resource fork")
        let originalPlist = try Data(contentsOf: nested)
        try (originalPlist + Data([0x0a])).write(to: nested)
        try await rejects(.publisher, "modified signed contents after launch") { _ = try service.installed(.storage) }
        try originalPlist.write(to: nested)
        try expect(try service.installed(.storage) == old, "restored fixture still managed")
        try expect(DiscoverTrust.attribute(storage, DiscoverTrust.quarantine) != nil, "launch keeps quarantine")
        let open = DiscoverInstaller.Request(action: .open, app: .storage, installed: old, catalogue: nil)
        try await service.perform(open) { _ in }
        try expect(try String(contentsOf: root.appendingPathComponent("opened"), encoding: .utf8) == storage.path,
                   "Open targets final path")
        var refused = service
        refused.launch = { _ in throw DiscoverFailure.launch }
        try await rejects(.launch, "Open failure") { try await refused.perform(open) { _ in } }
        try await service.perform(open) { _ in }
        try expect(try service.installed(.storage) == old, "open retry preserves managed copy")
        let upgrade = try fixture(second, v2)
        let update = try DiscoverInstaller.Request(action: .update, app: .storage, installed: old, catalogue: decode(envelope([v2])))
        var broken = upgrade
        broken.assess = { if $0.path == storage.path { throw DiscoverFailure.policy } }
        try await rejects(.policy, "failed final validation") { try await broken.perform(update) { _ in } }
        try expect(try service.installed(.storage) == old && clean(), "restored previous inode and version")
        var running = upgrade
        running.running = { _ in true }
        try await rejects(.running, "running app") { try await running.perform(update) { _ in } }
        let cancelUpdate = Task {
            try await upgrade.perform(update) { phase in
                if phase == .finishing { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { try await cancelUpdate.value; try expect(false, "cancel update") } catch is CancellationError {}
        try expect(try service.installed(.storage) == old && clean(), "cancel update preserves original")
        try await upgrade.perform(update) { _ in }
        guard let new = try service.installed(.storage) else { throw DiscoverFailure.changed }
        try expect(try new.build == 2 && clean(), "retry update")
        try await rejects(.changed, "stale confirmation") { try await service.perform(open) { _ in } }
        let downgrade = DiscoverInstaller.Request(action: .update, app: .storage, installed: new, catalogue: current)
        try await rejects(.changed, "downgrade") { try await service.perform(downgrade) { _ in } }
        let reopened = DiscoverInstaller.Request(action: .open, app: .storage, installed: new, catalogue: nil)
        try await upgrade.perform(reopened) { _ in }
        try expect(try upgrade.installed(.storage) == new, "open updated target")
        let remove = DiscoverInstaller.Request(action: .uninstall, app: .storage, installed: new, catalogue: nil)
        var denied = service
        denied.trash = { _ in throw CocoaError(.fileWriteNoPermission) }
        try await rejects(.permission, "Bin denied") { try await denied.perform(remove) { _ in } }
        try expect(try service.installed(.storage) == new, "Bin failure keeps app")
        let markup = release(other, app: .markup)
        let additional = try fixture(other, markup)
        try await additional.perform(.init(action: .install, app: .markup, installed: nil, catalogue: decode(envelope([markup])))) { _ in }
        try await service.perform(remove) { _ in }
        store.refresh()
        for _ in 0..<200 where store.isInstalled("storage") { try await Task.sleep(for: .milliseconds(10)) }
        try expect(!store.isInstalled("storage") && store.isInstalled("markup") && store.isAvailable("markup"), "refresh from disk")
        try expect(try clean() && String(contentsOf: document, encoding: .utf8) == "keep" &&
                   fm.fileExists(atPath: root.appendingPathComponent("Bin/Orbit Storage.app").path),
                   "scoped uninstall and document preservation")
    }
}
