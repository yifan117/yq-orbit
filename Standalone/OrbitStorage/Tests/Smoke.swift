// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import StorageCore

// Separate executable entry point for a temporary copy of the signed bundle.
// Never linked into the app, never opens a panel or starts Finder.
@main @MainActor
struct Smoke {
    struct Failure: Error { let line: Int }
    static func check(_ result: Bool, line: Int = #line) throws {
        if !result { throw Failure(line: line) }
    }

    static func settle(_ model: Explorer) async throws {
        for _ in 0..<500 {
            if !model.busy { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure(line: #line)
    }

    static func main() async throws {
        try check(Bundle.main.bundleIdentifier == "com.yqsoftware.OrbitStorage")
        try check(Bundle.main.url(forResource: "Storage", withExtension: "icns") != nil)
        try check(Bundle.main.url(forResource: "LICENSE", withExtension: "txt") != nil)

        let fm = FileManager.default
        guard let base = realpath(fm.temporaryDirectory.path, nil) else { throw Failure(line: #line) }
        defer { free(base) }
        let root = URL(fileURLWithPath: String(cString: base), isDirectory: true).appendingPathComponent(UUID().uuidString)
        let video = root.appendingPathComponent("Video", isDirectory: true)
        let file = video.appendingPathComponent("One.mov")
        try fm.createDirectory(at: video, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data(repeating: 0, count: 900).write(to: file)
        try Data(repeating: 1, count: 100).write(to: root.appendingPathComponent("Notes"))
        try Data([1]).write(to: root.appendingPathComponent(".remote.icloud"))
        let before = try fm.subpathsOfDirectory(atPath: root.path).sorted()

        let model = Explorer()
        try check(model.snapshot == nil && !model.busy)
        model.scan(root)
        try await settle(model)
        try check(model.problem == nil && model.listing?.folder.isPartial == true)
        try check(model.listing?.folder.sizes.apparent == 1000)
        try check(model.listing?.segments.map(\.fraction) == [0.9, 0.1])
        guard let child = model.listing?.ranked.first else { throw Failure(line: #line) }
        model.show(child)
        try await settle(model)
        try check(model.listing?.folder.name == "Video")
        try check(model.listing?.folder.sizes.apparent == 900)
        if let id = model.listing?.ranked.first {
            try check(model.snapshot?.revealURL(for: id)?.path == file.path)
        } else { throw Failure(line: #line) }

        model.show(child, by: .allocated)
        try await settle(model)
        try check(model.listing?.measure == .allocated)
        model.back()
        try await settle(model)
        try check(model.listing?.folder.id == 0)
        model.scan(video)
        model.cancel()
        try await Task.sleep(for: .milliseconds(30))
        try check(model.snapshot?.root == root && !model.busy)
        model.scan(file)
        try await settle(model)
        try check(model.problem != nil && model.snapshot?.root == root)
        model.scan(video)
        model.rescan()
        try await settle(model)
        try check(model.snapshot?.root == root && model.problem == nil)
        try check(try fm.subpathsOfDirectory(atPath: root.path).sorted() == before)
        try check(try Data(contentsOf: file) == Data(repeating: 0, count: 900))
        print("PASS packaged resources, scan, partial sizes, chart, navigation, reveal URL, metric, cancellation, error recovery, rescan and unchanged fixture")
    }
}
