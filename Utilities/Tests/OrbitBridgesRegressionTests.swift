// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Exercise native helper contracts.

import Foundation

enum OrbitBridgesRegressionTests {
    static func run(_ suite: TestSuite) {
        let idle = FanControlRecoveryContract.Controller()
        idle.ownership.isHeld = false
        idle.ownership.marker = false
        idle.hardware?.isManual = false
        idle.isCooling = false
        idle.owner = nil
        let session = UUID()
        let firstApply = idle.applyConfiguration(session: session, configuration: .manual(level: 65), duration: 5)
        suite.expect(firstApply.succeeded && idle.endsAtUptime == 105 && idle.ownership.isHeld &&
                     idle.ownership.marker && idle.owner == session, "a timed start acquires ownership before cooling")
        let denied = idle.applyConfiguration(session: UUID(), configuration: .manual(level: 70), duration: nil)
        suite.expect(denied.error == .alreadyControlled && idle.endsAtUptime == 105 &&
                     idle.hardware?.updates == [65], "a competing session cannot change a deadline or target")
        let replacement = idle.applyConfiguration(session: session, configuration: .manual(level: 70), duration: nil)
        suite.expect(replacement.succeeded && idle.endsAtUptime == nil && idle.endsAt == nil &&
                     idle.hardware?.updates == [65, 70], "an untimed update clears both deadlines")
        idle.connectionClosed(session)
        suite.expect(!idle.isCooling && idle.lastStopReason == .appDisconnected && idle.hardware?.restores == 1,
                     "disconnecting the original owner restores an updated session")

        let controller = FanControlRecoveryContract.Controller()
        controller.hardware?.temperatures = []
        controller.hardware?.controlIntact = false
        controller.ownership.canRemoveMarker = false
        controller.watchdogTick()
        suite.expect(controller.isRecovering && controller.ownership.isHeld &&
                     controller.hardware?.updates.isEmpty == true && controller.owner == nil,
                     "lost control with no sample retires the owner and retries marker cleanup without writes")
        controller.ownership.canRemoveMarker = true
        controller.watchdogTick()
        suite.expect(controller.lastStopReason == .temperatureUnavailable && !controller.ownership.isHeld &&
                     controller.hardware?.restores == 2 && controller.timer == nil,
                     "the retry preserves the sensor failure and releases the lock only after cleanup")

        typealias Recording = NotchPlaybackRoutingContract.Identity
        let title = "kMRMediaRemoteNowPlayingInfoTitle"
        let duration = "kMRMediaRemoteNowPlayingInfoDuration"
        let first = Recording([title: "  Song\n", duration: 12.49])
        let second = Recording([title: "Song", duration: 12.5])
        suite.expect(first != nil && first == Recording([title: "Song", duration: 12.0]) && first != second,
                     "fallback recording identity trims titles and rounds half seconds away from zero")
        let invalid = Recording([title: "Song", "itemIdentifier": "", duration: Double.nan,
                                 "kMRMediaRemoteNowPlayingInfoContentItemIdentifier": "ignored"])
        suite.expect(invalid == Recording([title: "Song"]) && invalid != nil,
                     "an unusable explicit ID and a non-finite duration fall back to title metadata")

        let entry = FinderNewFileMenuItem(id: UUID(), title: "Text", symbol: "doc")
        let menu = FinderNewFileSnapshot(enabled: true, language: "en", entries: [entry])
        let folder = FileManager.default.temporaryDirectory
        let missing = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = FinderNewFileExtension.destination(for: .contextualMenuForItems, snapshot: menu,
                                                             target: { nil }, selection: { [missing] })
        let toolbar = FinderNewFileExtension.destination(for: .toolbarItemMenu, snapshot: menu,
                                                         target: { missing }, selection: { [folder] })
        suite.expect(destination == missing && toolbar == nil,
                     "an unconfirmed directory hint works only for a selected item, never for the toolbar")

        let center = NotificationCenter()
        let event = FinderNewFileVolumeWatcher.workspaceEvents[0]
        let firstMount = URL(fileURLWithPath: "/Volumes/A", isDirectory: true)
        let nextMount = URL(fileURLWithPath: "/Volumes/B", isDirectory: true)
        var reads = 0
        var updates = [Set<URL>]()
        let watcher = FinderNewFileVolumeWatcher(workspace: center, kernelEvents: [], mountedVolumes: {
            reads += 1
            if reads == 1 { center.post(name: event, object: nil) }
            return reads == 1 ? [firstMount] : [nextMount, nextMount]
        }, apply: { urls in
            updates.append(urls)
            if updates.count == 1 { center.post(name: event, object: nil) }
        })
        withExtendedLifetime(watcher) {
            suite.expect(reads == 2 && updates.count == 2 && updates.first?.contains(firstMount) == true &&
                         updates.last?.contains(nextMount) == true && updates.last?.contains(firstMount) == false,
                         "nested mount notifications during read and apply share one follow-up snapshot")
        }
    }
}
