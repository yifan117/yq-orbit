// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026: refactored panel behaviour.

import AppKit
import SwiftUI

/// A retained SwiftUI hierarchy does not disappear when its NSWindow closes.
/// Report visibility asynchronously so clients can suspend live previews
/// without changing SwiftUI state during a layout pass.
struct WindowVisibilityReader: NSViewRepresentable {
    var includeOccluded = false
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> WindowVisibilityView {
        let view = WindowVisibilityView()
        view.includeOccluded = includeOccluded
        return view
    }
    func updateNSView(_ view: WindowVisibilityView, context: Context) {
        view.includeOccluded = includeOccluded
        view.onChange = onChange
        view.reportVisibility()
    }
    static func dismantleNSView(_ view: WindowVisibilityView, coordinator: ()) { view.stop() }
}

final class WindowVisibilityView: NSView {
    var includeOccluded = false
    var onChange: ((Bool) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var pending: DispatchWorkItem?
    private var reported: Bool?
    private var pendingClose = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    deinit {
        pending?.cancel()
        for token in observers { NotificationCenter.default.removeObserver(token) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detachObservers()
        if let host = window {
            var events = [NSWindow.didChangeOcclusionStateNotification]
            if includeOccluded { events.append(NSWindow.willCloseNotification) }
            observers = events.map { name in
                NotificationCenter.default.addObserver(forName: name, object: host, queue: .main) { [weak self] _ in
                    if name == NSWindow.willCloseNotification { self?.pendingClose = true }
                    self?.reportVisibility()
                }
            }
        }
        reportVisibility()
    }
    override func viewDidHide() { super.viewDidHide(); reportVisibility() }
    override func viewDidUnhide() { super.viewDidUnhide(); reportVisibility() }

    func reportVisibility() {
        // Keep the close even if a reopen replaces the pending layout read.
        if includeOccluded && (window?.isVisible != true || isHiddenOrHasHiddenAncestor) {
            pendingClose = true
        }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.deliverVisibility() }
        pending = work
        DispatchQueue.main.async(execute: work)
    }

    private func deliverVisibility() {
        guard let notify = onChange else { return }
        func publish(_ visible: Bool) {
            guard reported != visible else { return }
            reported = visible
            notify(visible)
        }

        // A close and reopen can share a run loop turn. Publish the
        // transition before reading the possibly reopened window.
        let closed = pendingClose && includeOccluded && reported == true
        pendingClose = false
        if closed { publish(false) }
        guard !isHiddenOrHasHiddenAncestor, let host = window, host.isVisible else {
            return publish(false)
        }
        publish(includeOccluded || host.occlusionState.contains(.visible))
    }

    private func detachObservers() {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
    }

    func stop() {
        pending?.cancel()
        pending = nil
        pendingClose = false
        onChange = nil
        detachObservers()
    }
}

/// An offscreen host may never advance an animated scroll. Move to the
/// selection immediately until the host can actually display the transition.
struct SelectionScrollReader<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @ViewBuilder let content: (ScrollViewProxy, Bool) -> Content

    static func allowsAnimation(visible: Bool, reduceMotion: Bool) -> Bool {
        visible && !reduceMotion
    }

    var body: some View {
        ScrollViewReader { proxy in
            content(proxy, Self.allowsAnimation(visible: visible, reduceMotion: reduceMotion))
                .background { WindowVisibilityReader { visible = $0 } }
        }
    }
}
