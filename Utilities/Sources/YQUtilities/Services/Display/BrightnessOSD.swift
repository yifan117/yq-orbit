// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.

import AppKit
import SwiftUI

/// A brief percentage overlay for brightness and monitor speaker presses. The disabled
/// feature owns no window, observer or timer.
enum BrightnessOSD {
    private static var presenter: Presenter?

    /// Volume presses skip the island's brightness face, which is for brightness only.
    static func show(displayID: CGDirectDisplayID, level: Double,
                     kind: BrightnessOSDView.Kind = .brightness) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                show(displayID: displayID, level: level, kind: kind)
            }
            return
        }
        if kind == .brightness, NotchSupport.routes(.brightness), NotchService.shared.showBrightness(level) {
            return
        }
        // A display mirroring another has no screen of its own; the overlay
        // goes on the screen the mirror set shares, in hardware or software.
        let sharedScreenID = CGDisplayPrimaryDisplay(displayID)
        let mirroredID = CGDisplayMirrorsDisplay(displayID)
        guard let screen = NSScreen.screens.first(where: {
            let number = ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            return number == displayID || number == sharedScreenID || number == mirroredID
        }) else { return }

        let content = BrightnessOSDView(level: level, kind: kind)
        if let presenter {
            presenter.host.rootView = content
            presenter.show(in: screen.frame)
        } else {
            let created = Presenter(content)
            presenter = created
            created.show(in: screen.frame)
        }
    }

    static func teardown() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { teardown() }
            return
        }
        presenter?.cancel()
        presenter?.panel.orderOut(nil)
        presenter = nil
    }

    static func dismiss() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { dismiss() }
            return
        }
        presenter?.fade()
    }

    // One host per panel, with a distinct lifetime for each visible update.
    // A completion from an old fade cannot hide a more recent key press.
    private final class Presenter {
        private final class Presentation {}
        private var current = Presentation()
        private var timeout: DispatchWorkItem?
        let panel = BrightnessOSD.makePanel()
        let host: NSHostingController<BrightnessOSDView>

        init(_ content: BrightnessOSDView) {
            host = NSHostingController(rootView: content)
            panel.contentViewController = host
        }

        func cancel() {
            timeout?.cancel()
            timeout = nil
        }

        func show(in screen: CGRect) {
            host.view.layoutSubtreeIfNeeded()
            let size = host.view.fittingSize
            let origin = CGPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2)
            panel.setFrame(CGRect(origin: origin, size: size), display: true)
            cancel()
            current = Presentation()
            let showing = panel.isVisible
            if !showing {
                panel.alphaValue = 0
                panel.orderFrontRegardless()
            }
            // A zero-duration replacement interrupts an in-progress fade.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = showing ? 0 : 0.10
                panel.animator().alphaValue = 1
            }
            if showing { panel.orderFrontRegardless() }

            let work = DispatchWorkItem { [weak self, current] in
                guard self?.current === current else { return }
                self?.fade()
            }
            timeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
        }

        func fade() {
            cancel()
            guard panel.isVisible else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.20
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self, current] in
                guard self?.current === current else { return }
                self?.panel.orderOut(nil)
            })
        }
    }

    private static func makePanel() -> NSPanel {
        let panel = OverlayPanel(contentRect: .zero,
                                 styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.sharingType = .none
        panel.collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications,
            .transient, .ignoresCycle,
        ]
        return panel
    }
}

/// Kept separate from the transient panel so the mandatory UI preview can
/// host and inspect the exact shipped surface.
struct BrightnessOSDView: View {
    enum Kind: Equatable {
        case brightness
        case volume
        case mutedVolume
    }

    let level: Double
    var kind: Kind = .brightness

    private var percentage: Int {
        BrightnessSupport.wholePercent(level)
    }

    private var filledSegments: Int {
        BrightnessSupport.filledBrightnessSegments(level)
    }

    private var symbol: String {
        switch kind {
        case .brightness: "sun.max.fill"
        case .volume: "speaker.wave.2.fill"
        case .mutedVolume: "speaker.slash.fill"
        }
    }

    var body: some View {
        let language = L10n.shared.language
        let labels = FeatureStrings.notch(language)
        VStack(spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 39, weight: .regular))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.white.opacity(0.82))
                .frame(height: 44)

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(percentage)")
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                Text("%")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.52))
            }
            .frame(height: 36)

            HStack(spacing: 2) {
                ForEach(0..<16, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(index < filledSegments
                              ? Color.white.opacity(0.70)
                              : Color.white.opacity(0.12))
                }
            }
            .frame(width: 152, height: 7)
        }
        .frame(width: 196, height: 154)
        .background(.regularMaterial,
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.08), lineWidth: 0.5)
        )
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind == .brightness ? labels.brightness : labels.volume)
        .accessibilityValue(kind == .mutedVolume
            ? FeatureStrings.brightness(language).mutedVolumeDescription(percent: percentage) : "\(percentage)%")
    }
}
