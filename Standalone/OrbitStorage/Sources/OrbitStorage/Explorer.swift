// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import StorageCore

@Observable @MainActor
final class Explorer {
    private(set) var snapshot: Snapshot?
    private(set) var listing: Listing?
    private(set) var activity: String?
    private(set) var discovered = 0
    var problem: String?
    var busy: Bool { activity != nil }

    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var job: Task<Void, Never>?

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.prompt = "Scan Folder"
        panel.message = "Orbit Storage reads names and sizes in this folder, including hidden items."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        scan(url)
    }

    func cancel() {
        generation = UUID()
        job?.cancel()
        job = nil
        activity = nil
        discovered = 0
    }

    func rescan() {
        if let snapshot { scan(snapshot.root, refreshing: snapshot) }
    }

    func scan(_ url: URL, refreshing previous: Snapshot? = nil) {
        let metric = listing?.measure ?? .apparent
        start("Scanning \(url.lastPathComponent)") { update in
            let tree = try StorageCore.Scanner().scan(url, refreshing: previous, progress: update)
            return (tree, try Listing(snapshot: tree, id: 0, measure: metric))
        }
    }

    func back() {
        if let parent = listing?.folder.parent { show(parent) }
    }

    func show(_ id: Int, by measure: Measure? = nil) {
        guard let snapshot, let listing, snapshot.items.indices.contains(id), snapshot.items[id].kind == .folder else { return }
        let metric = measure ?? listing.measure
        start("Sorting \(snapshot.items[id].name)") { _ in
            (snapshot, try Listing(snapshot: snapshot, id: id, measure: metric))
        }
    }

    private func start(_ title: String,
                       work: @escaping @Sendable (@Sendable (Int) -> Void) throws -> (Snapshot, Listing)) {
        cancel()
        activity = title
        problem = nil
        let token = generation
        let update: @Sendable (Int) -> Void = { [weak self] count in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.busy else { return }
                self.discovered = max(self.discovered, count)
            }
        }
        let worker = Task.detached(priority: .userInitiated) { try work(update) }
        job = Task {
            defer { if generation == token { cancel() } }
            do {
                let (tree, view) = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                guard generation == token else { return }
                snapshot = tree
                listing = view
            } catch {
                if generation == token && !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    func reveal(_ item: Item) {
        guard let url = snapshot?.revealURL(for: item.id) else {
            problem = "This item has moved or is unavailable. Rescan the folder to refresh its sizes."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
