// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation
import StorageCore

private struct Failure: Error {
    let line: Int
}

private func expect(_ result: Bool, line: Int = #line) throws {
    if !result { throw Failure(line: line) }
}

private func expectFailure(line: Int = #line, _ work: () throws -> Snapshot) throws {
    do {
        _ = try work()
        throw Failure(line: line)
    } catch is ScanError {}
}

@main
struct UnitChecks {
    static func main() async throws {
        try packagesHiddenUnicodeAndTrail()
        print("PASS packagesHiddenUnicodeAndTrail")
        try linksOutsideCyclesAndPipes()
        print("PASS linksOutsideCyclesAndPipes")
        try linkSummaryGrammar()
        print("PASS linkSummaryGrammar")
        try partialAccessAndCloud()
        print("PASS partialAccessAndCloud")
        try automaticDownloadsDisabled()
        print("PASS automaticDownloadsDisabled")
        try replacedAncestorIsNotRevealed()
        print("PASS replacedAncestorIsNotRevealed")
        try changedSelectionNeedsNewConsent()
        print("PASS changedSelectionNeedsNewConsent")
        try sparseSizeAndSaturation()
        print("PASS sparseSizeAndSaturation")
        try boundedDepthAndCount()
        print("PASS boundedDepthAndCount")
        try chartProportionsAndRemainder()
        print("PASS chartProportionsAndRemainder")
        try await manyEntriesAndCancellation()
        print("PASS manyEntriesAndCancellation")
    }
}

private typealias Scan = StorageCore.Scanner

private struct Fixture {
    let root: URL
    let fm = FileManager.default
    init() throws {
        guard let base = realpath(fm.temporaryDirectory.path, nil) else { throw Failure(line: #line) }
        defer { free(base) }
        root = URL(fileURLWithPath: String(cString: base), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func url(_ path: String) -> URL { root.appendingPathComponent(path, isDirectory: false) }
    func dir(_ path: String) throws { try fm.createDirectory(at: url(path), withIntermediateDirectories: true) }
    func write(_ path: String, _ count: Int) throws { try Data(repeating: 1, count: count).write(to: url(path)) }
    func clean() throws { try fm.removeItem(at: root) }
}

private func packagesHiddenUnicodeAndTrail() throws {
    let f = try Fixture()
    defer { try? f.clean() }
    try f.dir("Résumé 📁.app/Contents")
    try f.write("Résumé 📁.app/Contents/data", 50)
    try f.write(".hidden", 9)
    try f.dir("empty")
    let tree = try Scan().scan(f.root)
    try expect(tree.items[0].sizes.apparent == 59)
    try expect(tree.items[0].omitted == 0)
    guard let data = tree.items.first(where: { $0.name == "data" }) else { throw Failure(line: #line) }
    try expect(tree.trail(to: data.id).dropFirst().map(\.name) == ["Résumé 📁.app", "Contents", "data"])
    try expect(tree.revealURL(for: data.id)?.lastPathComponent == "data")
    try expect(tree.items.first { $0.name == "empty" }?.children == [])
    try expect(try Data(contentsOf: f.url("Résumé 📁.app/Contents/data")) == Data(repeating: 1, count: 50))
}

private func linksOutsideCyclesAndPipes() throws {
    let f = try Fixture()
    defer { try? f.clean() }
    try f.dir("selected/b")
    try f.dir("selected/a")
    try f.write("outside", 120)
    try f.write("selected/b/owned", 8)
    try f.fm.linkItem(at: f.url("selected/b/owned"), to: f.url("selected/a/first"))
    try f.fm.createSymbolicLink(at: f.url("selected/link"), withDestinationURL: f.url("outside"))
    try f.fm.createSymbolicLink(at: f.url("selected/b/back"), withDestinationURL: f.url("selected"))
    try f.fm.createSymbolicLink(at: f.url("selected/b/broken"), withDestinationURL: f.url("missing"))
    try expect(mkfifo(f.url("selected/fifo").path, 0o600) == 0)
    let tree = try Scan().scan(f.url("selected"))
    try expect(tree.items[0].sizes.apparent == 8)
    try expect(tree.items[0].excluded == 4)
    try expect(tree.items[0].duplicates == 1)
    try expect(tree.items.first { $0.name == "first" }?.sizes.apparent == 8)
    try expect(tree.items.first { $0.name == "owned" }?.kind == .duplicate)
    guard let link = tree.items.first(where: { $0.name == "back" }) else { throw Failure(line: #line) }
    try expect(tree.revealURL(for: link.id) == nil)
    try expectFailure { try Scan().scan(f.url("selected/b/back")) }
    try expectFailure { try Scan().scan(f.url("outside")) }
    try expectFailure { try Scan().scan(f.url("missing")) }
}

private func linkSummaryGrammar() throws {
    let f = try Fixture()
    defer { try? f.clean() }
    func summary() throws -> String? {
        try Listing(snapshot: Scan().scan(f.root), id: 0, measure: .apparent).linkSummary
    }
    try f.write("a", 1)
    try expect(try summary() == nil)
    try f.fm.linkItem(at: f.url("a"), to: f.url("b"))
    try expect(try summary() == "1 duplicate hard link skipped")
    try f.fm.createSymbolicLink(at: f.url("c"), withDestinationURL: f.url("a"))
    try expect(try summary() == "1 duplicate hard link skipped · 1 symbolic link or special item skipped")
    try f.fm.linkItem(at: f.url("a"), to: f.url("d"))
    try f.fm.createSymbolicLink(at: f.url("e"), withDestinationURL: f.url("a"))
    try expect(try summary() == "2 duplicate hard links skipped · 2 symbolic links or special items skipped")
}

private func partialAccessAndCloud() throws {
    let f = try Fixture()
    defer { try? f.clean() }
    try f.dir("parent/locked")
    try f.write("parent/locked/data", 10)
    try f.write("parent/visible", 20)
    try f.write(".archived.icloud", 30)
    try f.dir(".deferred.icloud")
    try f.write(".deferred.icloud/skip", 99)
    let path = f.url("parent/locked").path
    try expect(chmod(path, 0) == 0)
    defer { _ = chmod(path, 0o700) }
    let tree = try Scan().scan(f.root)
    try expect(tree.items[0].isPartial)
    try expect(tree.items[0].sizes.apparent == 20)
    try expect(tree.items.first { $0.name == "parent" }?.omitted == 1)
    try expect(tree.items.first { $0.name == "locked" }?.kind == .unavailable)
    try expect(tree.items.filter { $0.kind == .cloud }.count == 2)
    try expectFailure { try Scan().scan(f.url("parent/locked")) }
    try expectFailure { try Scan().scan(f.url(".deferred.icloud")) }
    try expect(Scan.placeholder("remote", flags: UInt32(SF_DATALESS)))
    try expect(!Scan.placeholder("downloaded", flags: 0))
}

private func automaticDownloadsDisabled() throws {
    let f = try Fixture()
    defer { try? f.clean() }
    for i in 0..<520 { try f.write("file\(i)", 0) }
    let policy = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
    let scope = IOPOL_SCOPE_THREAD
    let original = getiopolicy_np(policy, scope)
    try expect(original >= 0)
    defer { _ = setiopolicy_np(policy, scope, original) }
    try expect(setiopolicy_np(policy, scope, IOPOL_MATERIALIZE_DATALESS_FILES_ON) == 0)
    let tree = try Scan().scan(f.root) { _ in
        precondition(getiopolicy_np(policy, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }
    try expect(getiopolicy_np(policy, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_ON)
    try expect(tree.revealURL(for: 1) != nil)
    try expect(getiopolicy_np(policy, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_ON)
    try expectFailure { try Scan().scan(f.url("missing")) }
    try expect(getiopolicy_np(policy, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_ON)
}

private func replacedAncestorIsNotRevealed() throws {
    let f = try Fixture()
    defer { try? f.clean() }
    try f.dir("original")
    try f.write("original/a", 3)
    let tree = try Scan().scan(f.root)
    try expect(tree.revealURL(for: 2) != nil)
    try f.fm.moveItem(at: f.url("original"), to: f.url("renamed"))
    try f.fm.createSymbolicLink(at: f.url("original"), withDestinationURL: f.url("renamed"))
    try expect(tree.revealURL(for: 2) == nil)
}

private func sparseSizeAndSaturation() throws {
    let f = try Fixture()
    defer { try? f.clean() }
    try f.write("large", 1)
    let file = try FileHandle(forWritingTo: f.url("large"))
    let length: UInt64 = 1 << 36
    try file.truncate(atOffset: length)
    try file.close()
    let tree = try Scan().scan(f.root)
    try expect(tree.items[0].sizes.apparent == length)
    try expect(tree.items[0].sizes.allocated < length)
    var s = tree.items[0].sizes
    for _ in 0..<64 { s.add(s) }
    s.add(tree.items[0].sizes)
    try expect(s.overflow)
    try expect(s.apparent == UInt64.max)
    try expect(s.allocated == UInt64.max)
}

private func boundedDepthAndCount() throws {
    let f = try Fixture()
    defer { try? f.clean() }
    try f.dir("a/b/c")
    try f.write("a/b/c/hidden", 9)
    try f.write("visible", 4)
    let tree = try Scan(maxItems: 40, maxDepth: 2).scan(f.root)
    try expect(tree.items[0].isPartial)
    try expect(tree.items[0].sizes.apparent == 4)
    try expect(tree.items.first { $0.name == "b" }?.kind == .limit)
    let short = try Scan(maxItems: 2, maxDepth: 10).scan(f.root)
    try expect(short.items[0].isPartial)
    try expect(short.items.count == 2)
}

private func chartProportionsAndRemainder() throws {
    let f = try Fixture()
    defer { try? f.clean() }
    let empty = try Listing(snapshot: Scan().scan(f.root), id: 0, measure: .apparent)
    try expect(empty.segments.isEmpty)
    for n in 0...9 { try f.write("file\(n)", n) }
    let list = try Listing(snapshot: Scan().scan(f.root), id: 0, measure: .apparent)
    try expect(list.segments.map(\.bytes) == [9,8,7,6,5,4,6])
    try expect(list.segments.first?.fraction == 0.2)
    try expect(abs(list.segments.reduce(0) { $0 + $1.fraction } - 1) < 0.000001)
    try f.write("larger", 100_000)
    let tiny = try Listing(snapshot: Scan().scan(f.root), id: 0, measure: .apparent)
    try expect(tiny.segments.first?.shareText.hasPrefix("More than ") == true)
    try expect(tiny.segments.last?.shareText.hasPrefix("Less than ") == true)
}

private func manyEntriesAndCancellation() async throws {
    let f = try Fixture()
    defer { try? f.clean() }
    try f.write("data", 123)
    for n in 1...10_000 { try f.fm.linkItem(at: f.url("data"), to: f.url("l\(n)")) }
    let task = Task.detached { [root = f.root] in
        try Scan().scan(root) { _ in withUnsafeCurrentTask { $0?.cancel() } }
    }
    do {
        _ = try await task.value
        throw Failure(line: #line)
    } catch is CancellationError {}
    let tree = try Scan().scan(f.root)
    try expect(tree.items.count == 10_002)
    try expect(tree.items[0].duplicates == 10_000)
    try expect(tree.items[0].sizes.apparent == 123)
    try expect(try Listing(snapshot: tree, id: 0, measure: .allocated).ranked.count == 10_001)
}

private func changedSelectionNeedsNewConsent() throws {
    let f = try Fixture()
    defer { try? f.clean() }
    try f.dir("chosen/inner")
    let tree = try Scan().scan(f.url("chosen"))
    try f.fm.moveItem(at: f.url("chosen"), to: f.url("old"))
    try f.dir("chosen")
    try expectFailure { try Scan().scan(f.url("chosen"), refreshing: tree) }
    try f.fm.createSymbolicLink(at: f.url("link"), withDestinationURL: f.url("old"))
    try expectFailure { try Scan().scan(f.url("link/inner")) }
}
