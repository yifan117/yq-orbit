// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added 20 December 2026 by YQ Software Solutions for Shelf drag recovery.

import AppKit

enum OrbitStashRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Service = ShelfDragCompletionContract.Service
        let service = Service()
        func file(_ name: String, id: UUID = UUID(), bookmark: UInt8 = 1) -> Service.Item {
            Service.Item(id: id, payload: .file(URL(fileURLWithPath: "/fixtures/" + name, isDirectory: false)),
                         title: name, icon: NSImage(), isImage: false, bookmark: Data([bookmark]))
        }
        let a = file("a"), b = file("b"), missing = UUID()
        let movedA = file("new-a", id: a.id), movedB = file("new-b", id: b.id)
        service.items = [a, b]
        service.finishPreparingDrag(.init(living: [movedA, movedB], replacements: [(a, movedA), (b, movedB)],
                                          missingIDs: [missing]))
        suite.expect(service.replacements.isEmpty && service.removed.isEmpty,
                     "a partial drag leaves missing siblings alone and starts before the tile refresh")
        service.items = [file("a", id: a.id, bookmark: 2), b]
        var drained = false
        DispatchQueue.main.async { drained = true }
        let deadline = Date().addingTimeInterval(2)
        while !drained && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        suite.expect(drained && service.replacements.map(\.fileCandidate) == [movedB.fileCandidate],
                     "a changed bookmark rejects just its own stale replacement")
        service.finishPreparingDrag(.init(missingIDs: [missing]))
        suite.expect(service.removed == [missing], "an empty drag retires only confirmed missing IDs")
    }
}
