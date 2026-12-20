// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: share tracking callbacks and compute fills and markers on the same track axis.

import AppKit
import SwiftUI

/// AppKit owns tracking, keyboard input and accessibility; the cell only
/// draws the larger filled track used by the notch's level controls. The same
/// control carries the playback position, so every bar in the panel matches.
/// A vertical one is a fader filling from the bottom; the orientation is set
/// outright because AppKit fixes it from the frame it first sees, which under
/// SwiftUI is empty.
struct NotchLevelSlider: NSViewRepresentable {
    @Binding var value: Double
    let label: String
    var range: ClosedRange<Double> = 0...1
    var tint: Color = .white
    var vertical = false
    /// A slimmer drawing can retain the native control's full hit area.
    var trackThickness: CGFloat?
    /// A value worth a tick on the track, such as unity on a fader that boosts.
    var marker: Double?
    var valueLabel: String?
    /// A level moved from outside, by a key, eases to its new place; the
    /// playback position and a drag follow at once.
    var easesChanges = false
    /// A scroll over the bar moves the level; the playback position is not
    /// scrolled, since each step would seek.
    var scrollable = true
    var onEditingChanged: ((Bool) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSlider, context: Context) -> CGSize? {
        vertical ? CGSize(width: proposal.width ?? 28, height: proposal.height ?? 180)
            : CGSize(width: proposal.width ?? 180, height: proposal.height ?? 28)
    }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NotchLevelControl()
        let cell = NotchLevelCell()
        let track: (Bool) -> Void = { [weak coordinator = context.coordinator] active in
            coordinator?.trackingChanged(active)
        }
        slider.trackingChanged = track
        cell.trackingChanged = track
        slider.cell = cell
        slider.isVertical = vertical
        slider.minValue = 0
        slider.maxValue = 1
        slider.isContinuous = true
        slider.altIncrementValue = 0.01
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.changed(_:))
        slider.setAccessibilityLabel(label)
        context.coordinator.slider = slider
        return slider
    }

    static func dismantleNSView(_ slider: NSSlider, coordinator: Coordinator) {
        (slider as? NotchLevelControl)?.cancelScroll()
        coordinator.stopEasing()
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.parent = self
        let lower = range.lowerBound
        let upper = max(lower, range.upperBound)
        if slider.minValue != lower { slider.minValue = lower }
        if slider.maxValue != upper { slider.maxValue = upper }
        if slider.isVertical != vertical { slider.isVertical = vertical }
        (slider as? NotchLevelControl)?.scrollable = scrollable
        let cell = slider.cell as? NotchLevelCell
        cell?.fill = NSColor(tint)
        cell?.marker = marker
        cell?.trackThickness = trackThickness
        let bounded = value.isFinite ? min(upper, max(lower, value)) : lower
        if slider.doubleValue != bounded {
            let previous = cell?.drawnValue ?? slider.doubleValue
            slider.doubleValue = bounded
            let visible = slider.window?.occlusionState.contains(.visible) == true
            let animate = NotchSliderEasing.eases(enabled: easesChanges, onScreen: visible,
                                                   reduceMotion: context.environment.accessibilityReduceMotion,
                                                   tracking: cell?.isTracking != false)
            context.coordinator.transition(from: previous, to: bounded, animated: animate)
        }
        slider.isEnabled = context.environment.isEnabled
        if !scrollable || !slider.isEnabled { (slider as? NotchLevelControl)?.cancelScroll() }
        let span = upper - lower
        slider.setAccessibilityValueDescription(
            valueLabel ?? "\(Int((span > 0 ? (bounded - lower) / span * 100 : 0).rounded()))%")
        slider.setAccessibilityLabel(label)
    }

    final class Coordinator: NSObject {
        var parent: NotchLevelSlider
        weak var slider: NSSlider?
        private var editing = NotchSliderEditing()
        private var easing: NotchSliderEasing?
        private var timer: Timer?
        init(_ parent: NotchLevelSlider) { self.parent = parent }
        func trackingChanged(_ value: Bool) {
            if value { stopEasing() }
            editing.trackingChanged(value, onEditingChanged: parent.onEditingChanged)
        }

        func transition(from: Double, to: Double, animated: Bool) {
            guard animated else { return stopEasing() }
            ease(from: from, to: to)
        }

        func ease(from: Double, to: Double) {
            easing = NotchSliderEasing(from: from, to: to, start: CACurrentMediaTime())
            (slider?.cell as? NotchLevelCell)?.drawnValue = from
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        func stopEasing() {
            timer?.invalidate()
            timer = nil
            easing = nil
            guard let slider, let cell = slider.cell as? NotchLevelCell, cell.drawnValue != nil else { return }
            cell.drawnValue = nil
            slider.needsDisplay = true
        }

        private func tick() {
            guard let easing, let slider, let cell = slider.cell as? NotchLevelCell else { return stopEasing() }
            let step = easing.value(at: CACurrentMediaTime())
            guard !step.done else { return stopEasing() }
            cell.drawnValue = step.value
            slider.needsDisplay = true
        }
        @objc func changed(_ sender: NSSlider) {
            stopEasing()
            editing.valueChanged({ parent.value = sender.doubleValue }, onEditingChanged: parent.onEditingChanged)
        }
    }
}

private final class NotchLevelControl: NSSlider, SliderScrollTarget {
    var scrollable = true
    var acceptsSliderScroll: Bool { scrollable && isEnabled }
    var trackingChanged: ((Bool) -> Void)?
    private(set) var trackingMouse = false
    private var scroll = SliderScroll()
    private var scrolling = false
    private var pendingScrollEvents: [NSEvent] = []

    func cancelScroll() {
        finishScrollEditing()
        scroll = SliderScroll()
        pendingScrollEvents.removeAll()
    }

    private func finishScrollEditing() {
        guard scrolling else { return }
        scrolling = false
        trackingChanged?(false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelScroll() }
    }

    override func mouseDown(with event: NSEvent) {
        cancelScroll()
        guard isEnabled else { return }
        // AppKit can send its final action after the cell stops tracking.
        // Keep that action inside the same edit as the rest of this click.
        trackingMouse = true
        trackingChanged?(true)
        defer {
            trackingMouse = false
            trackingChanged?(false)
        }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard acceptsSliderScroll, maxValue >= minValue else {
            cancelScroll()
            return SliderScroll.pass(event, from: self)
        }
        if scroll.verticalOnly != isVertical {
            cancelScroll()
            scroll.verticalOnly = isVertical
        }
        let phase = event.phase
        let beginning = phase.contains(.began)
        if beginning {
            finishScrollEditing()
            pendingScrollEvents.removeAll(keepingCapacity: true)
            scrolling = true
            trackingChanged?(true)
        }
        let finished = phase.isEmpty || !event.momentumPhase.isEmpty || !phase.isDisjoint(with: [.ended, .cancelled])
        defer { if finished { finishScrollEditing() } }

        let decision = scroll.handle(event, current: doubleValue, range: minValue...maxValue)
        guard !scroll.isChoosingAxis else {
            if beginning || event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
                pendingScrollEvents.append(event)
            }
            return
        }
        deliver(decision, event: event)
    }

    private func deliver(_ decision: SliderScroll.Outcome, event: NSEvent) {
        // Drain before forwarding so a nested responder can start a fresh gesture.
        var queued = [NSEvent]()
        swap(&queued, &pendingScrollEvents)
        switch decision {
        case .pass:
            SliderScroll.pass(event, from: self, after: queued)
        case .move(let next) where next != doubleValue:
            doubleValue = next
            sendAction(action, to: target)
        case .move, .hold:
            break
        }
    }
}

private final class NotchLevelCell: NSSliderCell {
    var fill: NSColor = .white
    var marker: Double?
    var trackThickness: CGFloat?
    var trackingChanged: ((Bool) -> Void)?
    /// Where the bar is drawn while it eases to the slider's value.
    var drawnValue: Double?
    private(set) var isTracking = false
    private var isFader: Bool { isVertical }

    override func barRect(flipped: Bool) -> NSRect {
        let bounds = controlView?.bounds ?? .zero
        let breadth = isFader ? bounds.width : bounds.height
        let margin = max(1, trackThickness.map { (breadth - $0) / 2 } ?? breadth * 0.11)
        return bounds.insetBy(dx: isFader ? margin : 1, dy: isFader ? 1 : margin)
    }

    private func trackCell(_ active: Bool, in view: NSView) {
        isTracking = active
        if (view as? NotchLevelControl)?.trackingMouse != true { trackingChanged?(active) }
    }

    override func startTracking(at startPoint: NSPoint, in controlView: NSView) -> Bool {
        let started = super.startTracking(at: startPoint, in: controlView)
        if started { trackCell(true, in: controlView) }
        return started
    }

    override func stopTracking(last lastPoint: NSPoint, current stopPoint: NSPoint,
                               in controlView: NSView, mouseIsUp flag: Bool) {
        super.stopTracking(last: lastPoint, current: stopPoint, in: controlView, mouseIsUp: flag)
        trackCell(false, in: controlView)
    }

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let track = barRect(flipped: flipped)
        guard track.width > 0, track.height > 0 else { return }
        let radius = min(track.width, track.height) / 2
        let outline = NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        NSColor(UtilityStyle.peach).withAlphaComponent(0.17).setFill()
        track.fill()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let span = maxValue - minValue
        guard span > 0 else { return }
        let length = isFader ? track.height : track.width
        func distance(_ level: Double) -> CGFloat {
            length * CGFloat(min(1, max(0, (level - minValue) / span)))
        }
        func segment(at offset: CGFloat, extent: CGFloat) -> CGRect {
            if !isFader {
                return CGRect(x: track.minX + offset, y: track.minY, width: extent, height: track.height)
            }
            let y = flipped ? track.maxY - offset - extent : track.minY + offset
            return CGRect(x: track.minX, y: y, width: track.width, height: extent)
        }
        fill.withAlphaComponent(isEnabled ? 0.92 : 0.3).setFill()
        segment(at: 0, extent: distance(drawnValue ?? doubleValue)).fill()
        guard let marker, marker > minValue, marker < maxValue else { return }
        NSColor(UtilityStyle.peach).withAlphaComponent(0.8).setFill()
        segment(at: distance(marker) - 0.5, extent: 1).fill()
    }

    override func drawKnob(_ knobRect: NSRect) {}

    /// The knob is never drawn, so it has no length either. AppKit then maps
    /// the pointer across the whole track, as the fill is drawn, rather than
    /// along a run shortened by half a hidden knob at each end, which left the
    /// fill behind the pointer near the start and ahead of it near the end.
    override func knobRect(flipped: Bool) -> NSRect {
        let knob = super.knobRect(flipped: flipped)
        return isFader ? NSRect(x: knob.minX, y: knob.midY, width: knob.width, height: 0)
            : NSRect(x: knob.midX, y: knob.minY, width: 0, height: knob.height)
    }
}
