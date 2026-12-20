// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.

import Foundation
import os

enum CameraPreviewLayout {
    static let cornerRadius: CGFloat = 14
    static let borderWidth: CGFloat = 1

    /// Each edge needs half a corner radius plus the stroke. During
    /// collapse, one dimension can run out of space before the other.
    static func videoSize(in surface: CGSize) -> CGSize {
        func interior(_ span: CGFloat) -> CGFloat {
            max(0, span - (cornerRadius + 2 * borderWidth))
        }
        return CGSize(width: interior(surface.width), height: interior(surface.height))
    }
}

/// Only the cancellation flag crosses queues. Session changes still run
/// serially on the capture queue.
final class CameraPreviewRequest: Sendable {
    private let cancellation = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool { cancellation.withLock { $0 } }

    func cancel() {
        cancellation.withLock { $0 = true }
    }
}

enum NotchCameraSupport {
    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        // The module list already enforces feature availability, visibility
        // and the camera switch, including when the saved order is partial.
        NotchSupport.isEnabled(in: defaults) && NotchSupport.modules(in: defaults).contains(.camera)
    }

    static func canPresent(expanded: Bool, selected: NotchModule, appPanel: Bool,
                           captureControls: Bool, in defaults: UserDefaults = .standard) -> Bool {
        guard expanded, selected == .camera, !appPanel, !captureControls else { return false }
        return isEnabled(in: defaults)
    }
}
