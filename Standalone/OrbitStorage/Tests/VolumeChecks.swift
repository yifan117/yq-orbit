// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import StorageCore

// Invoked by the disk-image test only. The mounted image and its parent
// contain synthetic files. No installed volumes are enumerated.
@main struct VolumeChecks {
    struct Failure: Error {
        let line: Int
    }
    static func check(_ result: Bool, line: Int = #line) throws {
        if !result { throw Failure(line: line) }
    }

    static func main() throws {
        let volume = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let parent = volume.deletingLastPathComponent()
        let local = try StorageCore.Scanner().scan(parent)
        let mount = local.items.first { $0.name == volume.lastPathComponent }
        try check(mount?.kind == .mount)
        try check(mount?.children.isEmpty == true)
        try check(local.items[0].isPartial && local.items[0].sizes.apparent == 6)

        let chosen = volume.appendingPathComponent("Chosen", isDirectory: true)
        if CommandLine.arguments.last == "deny-root" {
            do {
                _ = try StorageCore.Scanner().scan(chosen)
                throw Failure(line: #line)
            } catch ScanError.unavailable {
                print("PASS denied root rejected")
                return
            }
        }
        let tree = try StorageCore.Scanner().scan(chosen)
        let top = tree.items[0]
        if CommandLine.arguments.last == "deny-folder" {
            try check(top.isPartial && top.sizes.apparent == 10)
            try check(tree.items.first { $0.name == "Hidden.app" }?.kind == .unavailable)
            print("PASS denied subfolder, partial 10 bytes")
            return
        }
        try check(!top.isPartial && top.sizes.apparent == 20)
        let listing = try Listing(snapshot: tree, id: 0, measure: .apparent)
        try check(listing.segments.map(\.bytes) == [10, 7, 3])
        var allocated: UInt64 = 0
        for item in tree.items where item.kind == .file {
            guard let url = tree.revealURL(for: item.id) else { throw Failure(line: #line) }
            var info = stat()
            try check(lstat(url.path, &info) == 0)
            allocated += UInt64(info.st_blocks) * 512
        }
        try check(allocated == top.sizes.allocated)
        try check(tree.items.contains { $0.name == "Résumé" })
        let refresh = try StorageCore.Scanner().scan(chosen, refreshing: tree)
        try check(refresh.items[0].sizes == top.sizes)
        print("PASS volume boundary, direct selection, Unicode, package, hidden file, reveal, rescan, 20 apparent bytes, \(allocated) allocated bytes")
    }
}
