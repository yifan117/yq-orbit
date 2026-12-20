// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20: Scope window notifications to each enabled interval.

import AppKit
import CoreGraphics

/// AppKit state is published on main; the pointer tap only reads the cache
/// and occasionally the WindowServer list. It never waits for main.
final class ScrollWheelTarget {
    static let shared = ScrollWheelTarget()

    private let cache = ScrollWheelTargetCache(ownProcessID: ProcessInfo.processInfo.processIdentifier)
    private var observation: WindowObservation?

    private init() {}

    func setEnabled(_ enabled: Bool) {
        precondition(Thread.isMainThread)
        cache.setEnabled(enabled)
        if enabled {
            publishWindows()
            if observation == nil {
                observation = WindowObservation(target: self)
            }
        } else {
            observation = nil
        }
    }

    private final class WindowObservation {
        private let tokens: [NSObjectProtocol]

        init(target: ScrollWheelTarget) {
            let changes = [
                NSApplication.didUpdateNotification,
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMoveNotification,
                NSWindow.didResizeNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification
            ]
            tokens = changes.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                    [weak target] _ in target?.publishWindows()
                }
            }
        }

        deinit {
            for token in tokens { NotificationCenter.default.removeObserver(token) }
        }
    }

    private func publishWindows() {
        // Stable identity order for cache equality, separate front-to-back
        // ordering for hit testing. Either list can include unnumbered windows.
        var records: [ScrollWheelTargetCache.OwnWindow] = []
        let windows = NSApp.windows
        records.reserveCapacity(windows.count)
        for window in windows {
            guard let id = Self.windowID(window) else { continue }
            records.append(.init(
                id: id,
                frame: window.frame,
                visible: window.isVisible && !window.isMiniaturized,
                alpha: Double(window.alphaValue),
                ignoresMouseEvents: window.ignoresMouseEvents,
                level: window.level.rawValue
            ))
        }
        records.sort { $0.id < $1.id }
        cache.update(ownWindows: records, orderedWindowIDs: NSApp.orderedWindows.compactMap(Self.windowID))
    }

    private static func windowID(_ window: NSWindow) -> CGWindowID? {
        CGWindowID(exactly: window.windowNumber)
    }

    func contains(_ point: CGPoint) -> Bool {
        cache.contains(point)
    }

    var clickThroughWindowIDs: Set<CGWindowID> { cache.clickThroughWindowIDs }
}
