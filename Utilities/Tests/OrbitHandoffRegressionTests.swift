// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

import Foundation

enum OrbitHandoffRegressionTests {
    static func run(_ suite: TestSuite) {
        var finished = false
        Task { @MainActor in
            checkOverlappingUploads(suite)
            await checkMissingSave(suite)
            finished = true
        }
        let deadline = Date().addingTimeInterval(5)
        while !finished && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        suite.expect(finished, "capture handoff checks finish")
    }

    @MainActor private static func checkOverlappingUploads(_ suite: TestSuite) {
        typealias Share = ScreenshotShareCompletionTests
        typealias Store = Share.ScreenshotLastCaptureStore
        let previous = (Store.stored, Store.isWithheld, Share.AppFeature.available)
        defer { (Store.stored, Store.isWithheld, Share.AppFeature.available) = previous }

        Share.AppFeature.available = true
        let uploader = Share.Uploader()
        uploader.uploadLastCapture()
        let first = uploader.completion
        uploader.beginLatestCapture(42)
        uploader.uploadLastCapture()
        let second = uploader.completion

        first?(nil)
        uploader.uploadLastCapture()
        suite.expect(first != nil && uploader.uploadedCaptures == [1, 42]
                     && uploader.uploadingCaptureID == uploader.latestCaptureID,
                     "a failed older upload leaves the newer shortcut upload protected from duplicate presses")
        second?(nil)
        suite.expect(uploader.uploadingCaptureID == nil, "the current failure releases its upload slot")
        uploader.uploadLastCapture()
        suite.expect(uploader.uploadedCaptures == [1, 42, 42], "only the current capture is retried")
        uploader.completion?(nil)
    }

    @MainActor private static func checkMissingSave(_ suite: TestSuite) async {
        typealias Shelf = ScreenshotAutoShelfTests
        let previous = (Shelf.AppFeature.available, Shelf.ScreenshotSupport.addsCaptures, Shelf.NSSound.beeps)
        defer { (Shelf.AppFeature.available, Shelf.ScreenshotSupport.addsCaptures, Shelf.NSSound.beeps) = previous }

        Shelf.AppFeature.available = true
        Shelf.ScreenshotSupport.addsCaptures = true
        let shelf = Shelf.ShelfService.shared
        let before = shelf.generated
        let service = Shelf.Service()
        service.autoShelvedItem = (UUID(), UUID())
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        service.autoShelve(43, saved: missing)
        suite.expect(service.autoShelvedItem == nil, "a new capture immediately drops the previous Shelf association")
        await service.settle()
        suite.expect(shelf.generated == before && !Shelf.ScreenshotRenderer.control.hasStarted(43),
                     "a missing saved file never falls back to rendering the original capture")
        suite.expect(Shelf.NSSound.beeps == previous.2 + 1 && service.autoShelfTasks.isEmpty
                     && service.autoShelvedItem == nil, "a failed Shelf read beeps once and retires its task")
    }
}
