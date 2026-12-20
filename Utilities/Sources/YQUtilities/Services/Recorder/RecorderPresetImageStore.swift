// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Stage private copies with scoped rollback and apply destination timing in one pass.

import Foundation

/// Presets own their pictures independently of the disposable recording.
/// Applying one makes fresh copies in the destination take, including for undo.
struct RecorderPresetImageStore {
    let directory: URL?

    init(directory: URL? = PrivateFileStore.containerURL?
        .appendingPathComponent("RecorderPresetImages", isDirectory: true)) {
        self.directory = directory?.resolvingSymlinksInPath().standardizedFileURL
    }

    func capture(_ images: [RecorderImageOverlay]) -> [RecorderImageOverlay]? {
        guard !images.isEmpty else { return [] }
        guard let directory, PrivateFileStore.createDirectory(at: directory) else { return nil }
        return copy(images, into: directory)
    }

    func restore(_ images: [RecorderImageOverlay], into take: RecorderTakeStore.Take,
                 duration: Double) -> [RecorderImageOverlay]? {
        guard duration.isFinite, duration > 0,
              images.allSatisfy({ owns(URL(fileURLWithPath: $0.path)) }) else { return nil }
        return copy(images, into: take.folder, span: duration)
    }

    /// Only retired preset files are passed here. Active edits have their own
    /// copies, so deleting a preset cannot invalidate the document or its undo.
    func remove(_ images: [RecorderImageOverlay]) {
        for image in images {
            let url = URL(fileURLWithPath: image.path)
            guard owns(url) else { continue }
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    private func owns(_ url: URL) -> Bool {
        guard let directory else { return false }
        let folder = url.deletingLastPathComponent().standardizedFileURL
        return folder.deletingLastPathComponent().path == directory.path
            && UUID(uuidString: folder.lastPathComponent) != nil
            && folder.resolvingSymlinksInPath() == folder
    }

    private func copy(_ images: [RecorderImageOverlay], into directory: URL,
                      span: Double? = nil) -> [RecorderImageOverlay]? {
        // Record only directories created by this transaction. A failed
        // import must leave both existing presets and undo snapshots intact.
        var created: [URL] = []
        defer {
            if created.count != images.count {
                for folder in created { try? FileManager.default.removeItem(at: folder) }
            }
        }

        var result = images
        for index in result.indices {
            let source = URL(fileURLWithPath: images[index].path)
            guard let file = RecorderTakeStore.shared.copyImage(at: source, into: directory) else {
                return nil
            }
            created.append(file.deletingLastPathComponent())
            result[index].id = UUID()
            result[index].path = file.path
            if let span {
                result[index].start = 0
                result[index].end = span
            }
        }
        return result
    }
}
