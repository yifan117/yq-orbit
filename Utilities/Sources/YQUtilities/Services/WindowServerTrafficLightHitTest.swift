// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

// Updated 20 December 2026 by YQ Software Solutions. Validate pointer coordinates before reading windows.
import CoreGraphics
import Darwin
import Foundation

/// One front-to-back snapshot for the pointer event. A display transition can
/// leave the pointer without usable coordinates. Skip the system query then.
struct PointerWindowSnapshot {
    let point: CGPoint
    let windows: [[String: Any]]
    let ownPID: pid_t

    init?(_ location: CGPoint, fetch: () -> [[String: Any]] = WindowServerSupport.onScreenWindowInfo) {
        guard location.x.isFinite && location.y.isFinite else { return nil }
        point = location
        ownPID = getpid()
        windows = fetch()
    }

    func window(allow: (pid_t) -> Bool) -> WindowServerWindowCandidate? {
        WindowServerSupport.windowCandidate(in: windows, at: point, ownProcessID: ownPID, pidIsEligible: allow)
    }

    func control(_ button: TrafficLightButton, allow: (pid_t) -> Bool) -> TrafficLightCandidate? {
        WindowServerSupport.trafficLightCandidate(in: windows, at: point, button: button,
                                                 ownProcessID: ownPID, pidIsEligible: allow)
    }
}

enum WindowServerWindowHitTest {
    static func candidate(at point: CGPoint,
                          pidIsEligible: (pid_t) -> Bool = { _ in true }) -> WindowServerWindowCandidate? {
        PointerWindowSnapshot(point)?.window(allow: pidIsEligible)
    }
}

enum WindowServerTrafficLightHitTest {
    static func candidate(at point: CGPoint,
                          button: TrafficLightButton,
                          pidIsEligible: (pid_t) -> Bool = { _ in true }) -> TrafficLightCandidate? {
        PointerWindowSnapshot(point)?.control(button, allow: pidIsEligible)
    }
}
