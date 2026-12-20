// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

@MainActor
final class Editor: NSObject, ObservableObject, NSOpenSavePanelDelegate {
    @Published var file: ImageFile?
    @Published var history = History()
    @Published var selection: UUID?
    @Published var tool = Tool.highlight
    @Published var zoom: CGFloat?
    @Published var busy = false
    @Published var message: String?
    private var exportFolder: URL?
    weak var window: NSWindow?
    var selected: Mark? { history.marks.first { $0.id == selection } }

    func put(_ mark: Mark) {
        var next = history.marks
        if let index = next.firstIndex(where: { $0.id == mark.id }) {
            next[index] = mark
        } else {
            next.append(mark)
        }
        history.commit(next)
        message = nil
        selection = mark.id
        tool = .select
    }

    @objc func delete() {
        history.commit(history.marks.filter { $0.id != selection })
        message = nil
        selection = nil
    }

    @objc func undo() {
        history.undo()
        selection = nil
        message = nil
    }
    @objc func redo() {
        history.redo()
        selection = nil
        message = nil
    }
    @objc func fit() { zoom = nil }

    func fitScale(in size: CGSize) -> CGFloat {
        guard let file else { return 1 }
        return min(
            1, max(1, size.width - 56) / file.size.width,
            max(1, size.height - 56) / file.size.height)
    }
    @objc func zoomIn() { scale(1.25) }
    @objc func zoomOut() { scale(0.8) }
    func scale(_ factor: CGFloat) {
        guard let size = window?.contentView?.bounds.size else { return }
        let fit = fitScale(in: CGSize(width: size.width, height: size.height - 141))
        zoom = min(16, max(min(0.05, fit), (zoom ?? fit) * factor))
    }

    func discardOK() -> Bool {
        guard !busy else {
            NSSound.beep()
            return false
        }
        guard history.dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard unexported edits?"
        alert.informativeText = "Your original will stay untouched. Cancel to export a PNG copy first."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func showError(_ error: Error) {
        guard let window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }

    @objc func choose() {
        guard let window, !busy else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ImageFile.types
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.open(url) }
        }
    }

    func open(_ url: URL) {
        guard discardOK() else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let next = try await Task.detached(priority: .userInitiated) { try ImageFile(url) }.value
                file = next
                exportFolder = nil
                tool = .highlight
                history = History()
                selection = nil
                zoom = nil
                message = nil
            } catch { showError(error) }
        }
    }

    func panel(_ sender: Any, validate url: URL) throws {
        try file?.validate(url)
    }

    @objc func save() {
        guard let file, let window, !busy else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let directory = exportFolder ?? file.url.deletingLastPathComponent()
        panel.directoryURL = directory
        panel.nameFieldStringValue = file.suggestedName(in: directory)
        panel.prompt = "Export copy"
        panel.message = "Choose a new name. Redactions are permanent in the flattened PNG."
        panel.delegate = self
        let marks = history.marks
        busy = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .OK, let url = panel.url else {
                self.busy = false
                return
            }
            Task {
                defer { self.busy = false }
                do {
                    _ = try await Task.detached(priority: .userInitiated) { try file.export(marks, to: url) }
                        .value
                    self.exportFolder = url.deletingLastPathComponent()
                    self.history.didExport()
                    self.message = "Exported " + url.lastPathComponent
                } catch { self.showError(error) }
            }
        }
    }
}
