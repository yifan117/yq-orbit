// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20: Test Shelf identity and nested store recovery.

import Foundation

enum OrbitDrawerRegressionTests {
    static func run(_ suite: TestSuite) {
        let store = Data("""
        [{"kind":"batch","children":[
          {"kind":"text","pinned":false,"text":"first","id":null,"title":null},
          {"kind":"file","bookmark":false},
          {"kind":"batch","children":[{"kind":"future"}]},
          {"kind":"link","children":null,"pinned":true,"url":"https://example.invalid"}
        ]},{"kind":"batch","children":{}},{"kind":"text","text":"last"}]
        """.utf8)
        guard case let .partial(rows) = ShelfPersistenceSupport.load(store),
              rows.count == 2, let children = rows[0].children, children.count == 3 else {
            suite.expect(false, "malformed fields drop their own row and leave a partial store")
            return
        }
        suite.expect(rows[1].text == "last" && children[0].text == "first" && children[0].title.isEmpty
                     && children[0].pinned == nil && children[0].id != rows[1].id,
                     "missing identifiers get independent defaults and false pins normalize away")
        suite.expect(children[1].children == [] && children[2].children == nil && children[2].pinned == true,
                     "an emptied array remains distinguishable from a null array")
        do {
            try checkIdentity(suite)
        } catch {
            suite.expect(false, "temporary bookmark fixture failed: \(error)")
        }
    }

    private static func checkIdentity(_ suite: TestSuite) throws {
        typealias Files = ShelfFileResolution
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let first = root.appendingPathComponent("first")
        let other = root.appendingPathComponent("other")
        let moved = root.appendingPathComponent("moved")
        try Data([1]).write(to: first)
        try Data([2]).write(to: other)
        let saved = Files.Candidate(shelving: first)
        let legacy = try first.bookmarkData(includingResourceValuesForKeys: [.volumeUUIDStringKey, .creationDateKey, .pathKey])
        try manager.moveItem(at: first, to: moved)
        guard let fresh = Files.bookmark(for: moved), let foreign = Files.bookmark(for: other) else {
            suite.expect(false, "temporary files can be bookmarked")
            return
        }
        func opens(_ original: Data?, _ renewal: Data?) -> Bool {
            let tile = Files.Candidate(id: saved.id, url: first, bookmark: original)
            let file = Files.File(id: saved.id, url: moved, healed: true, bookmark: renewal)
            return tile.openingURL(in: Files.Result(living: [file]))?.isFileReferenceURL() == true
        }
        suite.expect(opens(saved.bookmark, fresh) && opens(legacy, fresh),
                     "current and legacy bookmarks follow the same file through a rename")
        suite.expect(!opens(saved.bookmark, foreign) && !opens(foreign, fresh),
                     "neither snapshot can vouch for the other during renewal")
        suite.expect(!opens(nil, fresh) && !opens(saved.bookmark, Data([0])),
                     "a missing original or unreadable renewal blocks opening")
    }
}
