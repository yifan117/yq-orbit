// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@MainActor
final class DiscoverInstallStore: ObservableObject {
    static let shared = DiscoverInstallStore(installer: .production())

    @Published private(set) var installed = [DiscoverApp: DiscoverIdentity]()
    @Published private(set) var catalogue: DiscoverCatalogue?
    @Published private(set) var active: DiscoverApp?
    @Published private(set) var phase = DiscoverInstaller.Phase.checking
    @Published private(set) var cancelling = false
    @Published var errors = [DiscoverApp: DiscoverFailure]()

    private var retries = [DiscoverApp: DiscoverInstaller.Request]()
    private let installer: DiscoverInstaller
    private var operation: Task<Void, Never>?
    private var scan: Task<Void, Never>?
    private var activation: NSObjectProtocol?
    private var lastFetch = Date.distantPast

    init(installer: DiscoverInstaller) {
        self.installer = installer
        activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    deinit {
        if let activation { NotificationCenter.default.removeObserver(activation) }
        scan?.cancel()
    }

    func isInstalled(_ appID: String) -> Bool {
        guard let app = DiscoverApp(rawValue: appID) else { return false }
        return installed[app] != nil
    }

    func isAvailable(_ appID: String) -> Bool {
        guard let app = DiscoverApp(rawValue: appID) else { return false }
        return installed[app] != nil || release(app) != nil
    }

    func release(_ app: DiscoverApp) -> DiscoverRelease? {
        guard catalogue?.current == true else { return nil }
        return catalogue?.releases.first { $0.app == app }
    }

    func refresh() {
        guard active == nil else { return }
        scan?.cancel()
        scan = Task { [weak self, installer] in
            let inventory = await installer.inventory()
            guard !Task.isCancelled, let self else { return }
            self.installed = inventory
            if self.catalogue?.current != true { self.catalogue = nil }
            guard self.catalogue == nil || Date().timeIntervalSince(self.lastFetch) >= 900 else { return }
            guard let catalogue = try? await installer.catalogue(), !Task.isCancelled else { return }
            self.catalogue = catalogue
            self.lastFetch = Date()
        }
    }

    func request(_ action: DiscoverInstaller.Action, _ app: DiscoverApp) -> DiscoverInstaller.Request {
        .init(action: action, app: app, installed: installed[app], catalogue: catalogue)
    }

    func start(_ request: DiscoverInstaller.Request) {
        guard active == nil else { return }
        let app = request.app
        retries[app] = nil
        let installing = request.action == .install || request.action == .update
        guard request.installed == installed[app], !installing || request.release == release(app) else {
            errors[app] = .changed
            return
        }
        scan?.cancel()
        errors[app] = nil
        active = app
        phase = .checking
        cancelling = false
        operation = Task {
            var failure: DiscoverFailure?
            do {
                try await installer.perform(request) { [self] stage in
                    await self.setPhase(stage)
                }
            } catch {
                if !Task.isCancelled { failure = error as? DiscoverFailure ?? .transfer }
            }
            // Inventory must still run after a cancelled download.
            installed = await installer.inventory()
            if let failure, [.transfer, .space, .permission, .running, .busy, .launch].contains(failure),
               installed[app] == request.installed {
                retries[app] = request
            }
            errors[app] = failure
            active = nil
            operation = nil
            cancelling = false
        }
    }

    func retryRequest(_ app: DiscoverApp) -> DiscoverInstaller.Request? { retries[app] }

    private func setPhase(_ phase: DiscoverInstaller.Phase) { self.phase = phase }

    func cancel() {
        guard active != nil, phase.cancellable else { return }
        cancelling = true
        operation?.cancel()
    }
}

@MainActor
struct DiscoverInstallControl: View {
    let appID: String
    @ObservedObject private var store: DiscoverInstallStore

    init(appID: String) {
        self.init(appID: appID, store: .shared)
    }

    init(appID: String, store: DiscoverInstallStore) {
        self.appID = appID
        self.store = store
    }

    @State private var pending: DiscoverInstaller.Request?

    var body: some View {
        if let app = DiscoverApp(rawValue: appID), store.isAvailable(appID) {
            HStack(spacing: 8) {
                if store.active == app {
                    ProgressView().controlSize(.small)
                    Text(store.cancelling ? "Cancelling…" : store.phase.rawValue)
                        .font(.caption).foregroundStyle(.secondary)
                    if store.phase.cancellable && !store.cancelling {
                        Button("Cancel") { store.cancel() }
                    }
                } else {
                    actions(app).disabled(store.active != nil)
                }
            }
            .buttonStyle(.bordered)
            .fixedSize(horizontal: false, vertical: true)
            .alert("\(pending?.action.rawValue ?? "") \(app.name)?",
                   isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                   presenting: pending) { request in
                if request.action == .uninstall {
                    Button("Move to Bin", role: .destructive) { store.start(request) }
                } else {
                    Button(request.action.rawValue) { store.start(request) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { request in
                if request.action == .uninstall {
                    Text("Only ~/Applications/\(app.filename) will move to the Bin. Your documents and settings stay in place.")
                } else if let release = request.release {
                    let size = ByteCountFormatter.string(fromByteCount: Int64(release.bytes), countStyle: .file)
                    Text("A separate app by YQ Software Solutions.\n\nVersion \(release.version) · \(size)\n~/Applications/\(app.filename)\n\nOrbit will verify the download, developer and notarisation before installation.")
                }
            }
            .alert("\(app.name) couldn’t complete this action",
                   isPresented: Binding(get: { store.errors[app] != nil },
                                        set: { if !$0 { store.errors[app] = nil } }),
                   presenting: store.errors[app]) { _ in
                if let retry = store.retryRequest(app) {
                    Button("Retry") { store.start(retry) }
                }
                Button("Close", role: .cancel) { store.refresh() }
            } message: { failure in
                Text(failure.rawValue)
            }
        }
    }

    @ViewBuilder private func actions(_ app: DiscoverApp) -> some View {
        if let identity = store.installed[app] {
            Button("Open") { store.start(store.request(.open, app)) }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("Open \(app.name)")
            if let release = store.release(app), release.build > identity.build {
                Button("Update") { pending = store.request(.update, app) }
                    .accessibilityLabel("Update \(app.name) to \(release.version)")
            }
            Menu {
                Text("Installed · \(identity.version) (\(identity.build))")
                Button("Uninstall…", role: .destructive) { pending = store.request(.uninstall, app) }
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel("Manage \(app.name)")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Manage \(app.name)")
        } else {
            Button("Install") { pending = store.request(.install, app) }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("Install \(app.name)")
        }
    }
}
