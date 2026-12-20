// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Pin path precedence and FSEvent gap handling.

extension Review {
    static func checkPaths() {
        func candidate(_ path: String, exact: Bool = true, selected: Bool = false) -> ScanCandidate {
            ScanCandidate(url: URL(fileURLWithPath: "/fixture/" + path, isDirectory: true),
                          category: .support, ownerBundleID: exact ? "test.app" : "test.suite",
                          ownerGroupID: nil, evidenceBundleID: nil,
                          confidence: exact ? .exact : .related, include: selected)
        }
        let rows = dedupe([candidate("A", exact: false), candidate("A/child"),
                           candidate("A/child/logs"), candidate("AB", exact: false, selected: true),
                           candidate("AB"), candidate("AB/part", exact: false), candidate("C", exact: false)])
        precondition(rows.map { $0.url.lastPathComponent } == ["C", "AB", "child"])
        precondition(rows[1].ownerBundleID == "test.app" && rows[1].include)
        precondition(!rows[0].include && !rows[2].include)
        let protected = dedupe([candidate("AB", exact: false, selected: true), candidate("AB"),
                                candidate("AB/part")])
        precondition(protected.count == 1 && protected[0].confidence == .exact && !protected[0].include)
        let reversed = dedupe([candidate("AB"), candidate("AB", exact: false, selected: true)])
        precondition(reversed.count == 1 && reversed[0].confidence == .exact && reversed[0].include)
    }

    static func checkEvents() {
        let rename = FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed)
        let directory = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir)
        let move = rename | directory
        let row: [String: Any] = ["path": "/fixture/Example.app", "fileID": NSNumber(value: UInt64.max)]
        let records = [row, row, [:], row, row]
        let ids: [FSEventStreamEventId] = [11, 12, 13, 14, 15]
        func read(_ last: FSEventStreamEventFlags) -> [Rename]? {
            [move, rename, move, directory, last].withUnsafeBufferPointer { flags in
                ids.withUnsafeBufferPointer { Rename.batch(records, flags: flags, ids: $0) }
            }
        }
        let accepted = read(move)
        precondition(accepted?.map(\.id) == [11, 15])
        precondition(accepted?.first?.inode == UInt64.max && accepted?.last?.path == "/fixture/Example.app")
        for gap in [kFSEventStreamEventFlagMustScanSubDirs, kFSEventStreamEventFlagUserDropped,
                    kFSEventStreamEventFlagKernelDropped, kFSEventStreamEventFlagEventIdsWrapped] {
            precondition(read(move | FSEventStreamEventFlags(gap)) == nil)
        }
    }
}

Review.checkPaths()
Review.checkEvents()
print("Maintenance path and Trash event checks passed")
