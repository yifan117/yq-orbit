// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20. Unify wheel conversion, gesture state and target lookup.
// Modified by YQ Software Solutions on 2026-12-20. Classify wheel phases and search the timestamp ring by distance.

import Foundation
import CoreGraphics

enum ScrollHorizontalModifier: String, CaseIterable {
    case shift, option, control, command

    init(storageValue: String?) {
        self = storageValue.flatMap(Self.init(rawValue:)) ?? .shift
    }

    var flag: CGEventFlags {
        switch self {
        case .shift: return .maskShift
        case .option: return .maskAlternate
        case .control: return .maskControl
        case .command: return .maskCommand
        }
    }

    func isHeldAlone(in flags: CGEventFlags) -> Bool {
        flags.intersection([.maskShift, .maskAlternate, .maskControl, .maskCommand]) == flag
    }
}

enum ScrollZoomModifier: String, CaseIterable {
    case none, option, control, command

    init(storageValue: String?) {
        self = storageValue.flatMap(Self.init(rawValue:)) ?? .none
    }

    var modifier: ScrollHorizontalModifier? {
        ScrollHorizontalModifier(rawValue: rawValue)
    }
}

enum ScrollWheelAxis {
    case vertical, horizontal
}

struct ScrollZoomAction {
    let axis: ScrollWheelAxis
    let modifier: ScrollHorizontalModifier
    let delta: Double
}

struct ScrollZoomPreferences: Equatable {
    let pinchZoom: ScrollHorizontalModifier?

    var isEnabled: Bool {
        pinchZoom != nil
    }

    init(isAvailable: Bool, boolFor: (String) -> Bool, stringFor: (String) -> String?) {
        func modifier(_ enabled: String, _ key: String) -> ScrollHorizontalModifier? {
            isAvailable && boolFor(enabled) ? ScrollZoomModifier(storageValue: stringFor(key)).modifier : nil
        }
        pinchZoom = modifier(DefaultsKey.pinchZoomEnabled, DefaultsKey.pinchZoomModifier)
    }

    func action(for event: CGEvent) -> ScrollZoomAction? {
        guard let modifier = pinchZoom else { return nil }
        for axis in [ScrollWheelAxis.vertical, .horizontal] {
            if let delta = ScrollWheelSupport.zoomDelta(event, modifier: modifier, axis: axis) {
                return ScrollZoomAction(axis: axis, modifier: modifier, delta: delta)
            }
        }
        return nil
    }
}

struct ScrollZoomGestureState {
    private struct Pinch: Equatable {
        let key: ScrollHorizontalModifier
        let origin: CGPoint
    }

    private var active: Pinch?
    private(set) var preferences: ScrollZoomPreferences?
    private var armed: ScrollZoomPreferences?
    var pinchModifier: ScrollHorizontalModifier? { active?.key }
    var pinchLocation: CGPoint? { active?.origin }

    mutating func update(_ preferences: ScrollZoomPreferences) -> Bool {
        guard preferences != self.preferences else { return false }
        let ended = stop()
        self.preferences = preferences
        return ended
    }

    mutating func start() {
        armed = preferences?.isEnabled == true ? preferences : nil
    }

    mutating func stop() -> Bool {
        preferences = nil
        armed = nil
        return endPinch()
    }

    func accepts(_ preferences: ScrollZoomPreferences) -> Bool { armed == preferences }

    mutating func beginPinch(_ modifier: ScrollHorizontalModifier, at point: CGPoint) -> (endPrevious: Bool, begin: Bool) {
        // Moving to another view needs a new AppKit gesture even within one window.
        let next = Pinch(key: modifier, origin: point)
        defer { active = next }
        guard active != next else { return (false, false) }
        return (active != nil, true)
    }

    mutating func endPinch() -> Bool {
        defer { active = nil }
        return active != nil
    }
}

/// Both independently installed direction features share one tap. Resolve their
/// effective settings once so raw and smoothed wheels honor removal identically.
struct ScrollDirectionPreferences {
    let invertVertical: Bool
    let invertHorizontal: Bool
    let horizontalModifier: ScrollHorizontalModifier?
    let zoom: ScrollZoomPreferences

    var isEnabled: Bool {
        invertVertical || invertHorizontal || horizontalModifier != nil || zoom.isEnabled
    }

    init(isAvailable: (AppFeature) -> Bool,
         boolFor: (String) -> Bool,
         stringFor: (String) -> String?) {
        invertVertical = isAvailable(.scrollInverter) && boolFor(DefaultsKey.scrollInverterEnabled)
        invertHorizontal = isAvailable(.scrollInverter) && boolFor(DefaultsKey.scrollInverterHorizontalEnabled)
        horizontalModifier = isAvailable(.scrollHorizontal) && boolFor(DefaultsKey.scrollHorizontalEnabled)
            ? ScrollHorizontalModifier(storageValue: stringFor(DefaultsKey.scrollHorizontalModifier)) : nil
        zoom = ScrollZoomPreferences(isAvailable: isAvailable(.scrollZoom),
                                     boolFor: boolFor, stringFor: stringFor)
    }

    init(defaults: UserDefaults = .standard) {
        self.init(isAvailable: { defaults.bool(forKey: $0.availabilityKey) },
                  boolFor: { defaults.bool(forKey: $0) },
                  stringFor: { defaults.string(forKey: $0) })
    }
}

struct ScrollWheelEventTraits: Equatable {
    let isContinuous: Bool
    let momentumPhase: Int64
    let scrollPhase: Int64
    let scrollCount: Int64
}

extension ScrollWheelEventTraits {
    init(_ event: CGEvent) {
        isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        scrollCount = event.getIntegerValueField(.scrollWheelEventScrollCount)
    }

    // Each tap owns its own history. Read the previous phase before advancing it.
    func isWheel(at timestamp: UInt64, lastPhase: inout UInt64?) -> Bool {
        defer {
            if scrollPhase != 0 || momentumPhase != 0 { lastPhase = timestamp }
        }
        return ScrollWheelSupport.isMouseWheel(self, secondsSinceLastGesturePhase: lastPhase.map {
            Double(timestamp &- $0) / 1_000_000_000
        })
    }
}

struct ScrollWheelInversionPlan: Equatable {
    let vertical: Bool
    let horizontal: Bool
}

/// The three delta fields a scroll event carries per axis: the line count,
/// the point count and the fixed-point line count.
struct ScrollWheelAxisDelta: Equatable {
    var line: Int64
    var point: Int64
    var fixedPoint: Double

    var hasMovement: Bool { line != 0 || point != 0 || fixedPoint != 0 }
}

private extension ScrollWheelAxis {
    var fields: (line: CGEventField, point: CGEventField, fixed: CGEventField) {
        switch self {
        case .vertical:
            return (.scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1)
        case .horizontal:
            return (.scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2)
        }
    }
}

extension ScrollWheelAxisDelta {
    init(_ event: CGEvent, axis: ScrollWheelAxis) {
        let fields = axis.fields
        line = event.getIntegerValueField(fields.line)
        point = event.getIntegerValueField(fields.point)
        fixedPoint = event.getDoubleValueField(fields.fixed)
    }

    func cappedLines(continuous: Bool, linesPerNotch: Int) -> Double {
        let ticks = continuous
            ? ScrollWheelSupport.continuousTicks(fixedPointDelta: fixedPoint, pointDelta: Double(point))
            : ScrollWheelSupport.discreteTicks(line: line, fixedPoint: fixedPoint, point: point)
        return ScrollWheelSupport.linearLines(ticks: ticks, linesPerNotch: linesPerNotch)
    }

    fileprivate func scaled(by factor: Int64) -> Self? {
        guard factor != 1, hasMovement else { return nil }
        return Self(line: Int64(Int16(clamping: line * factor)),
                    point: Int64(Int32(clamping: point * factor)),
                    fixedPoint: fixedPoint * Double(factor))
    }

    fileprivate func writePrecision(to event: CGEvent, axis: ScrollWheelAxis) {
        event.setIntegerValueField(axis.fields.point, value: point)
        event.setDoubleValueField(axis.fields.fixed, value: fixedPoint)
    }
}

/// Tells mouse wheels apart from touch devices, shared by the scroll
/// inverter and smooth scrolling so both features classify events the same
/// way: discrete events are wheels; events flagged continuous are wheels
/// only when they carry no gesture phase at all (how some mouse drivers
/// report their wheels).
enum ScrollWheelSupport {
    /// Both wheel taps share a stage and retain their head/tail ordering.
    /// At this stage the event has its target process and window, which a
    /// smooth glide must retain when posting directly to the receiving app.
    /// It also sees remote screens' scroll, which both taps leave alone
    /// (`ScrollWheelHIDStageLedger`).
    static let tapLocation: CGEventTapLocation = .cgAnnotatedSessionEventTap

    /// How long after a gesture-phased event a phaseless continuous event is
    /// still attributed to the same touch device.
    static let touchGestureGraceSeconds: TimeInterval = 1.0

    /// Marks a smooth glide so neither feature handles it twice if another
    /// input tool reinjects the targeted frame into the global event stream.
    /// Its direction and linear cap have already been applied.
    static let syntheticTag: Int64 = 0x564F5253  // "VORS"
    /// A redirected vertical wheel is not a physical side wheel. The session
    /// tap uses this marker to leave it out of side-wheel shortcut matching.
    static let horizontalRedirectTag: Int64 = 0x564F5248  // "VORH"

    /// Points in one scroll line. The window server measures the fixed-point
    /// delta in lines, so an event that moved forty points reports four;
    /// replaying that number as pixels would travel a tenth of the distance.
    static let pointsPerLine: Double = 10

    /// Called only after wheel classification and the scroll-direction exception
    /// check. Consume the modifier so the receiving app cannot redirect or zoom
    /// the transformed event a second time. Other shortcut combinations keep
    /// their native meaning, as do wheels already supplying a horizontal axis.
    @discardableResult
    static func redirectVerticalScroll(_ event: CGEvent, modifier: ScrollHorizontalModifier,
                                       targetsOwnWindow: @autoclosure () -> Bool = false) -> Bool {
        guard modifier.isHeldAlone(in: event.flags) else { return false }

        guard isVerticalOnly(event) else { return false }
        // Our capture/editor windows use these same modifiers for their own
        // wheel gestures. Resolve the target only for a tick we would redirect.
        guard !targetsOwnWindow() else { return false }

        moveVerticalToHorizontal(event)
        event.flags.remove(modifier.flag)
        event.setIntegerValueField(.eventSourceUserData, value: horizontalRedirectTag)
        return true
    }

    /// Movement on the vertical axis only, as a plain mouse wheel sends it.
    static func isVerticalOnly(_ event: CGEvent) -> Bool {
        ScrollWheelAxisDelta(event, axis: .vertical).hasMovement
            && !ScrollWheelAxisDelta(event, axis: .horizontal).hasMovement
    }

    /// The signed distance from either wheel axis, but only while the selected
    /// modifier is the sole shortcut modifier. This keeps ordinary app
    /// shortcuts and native two-axis scrolling intact.
    static func zoomDelta(_ event: CGEvent, modifier: ScrollHorizontalModifier,
                          axis: ScrollWheelAxis) -> Double? {
        guard modifier.isHeldAlone(in: event.flags) else { return nil }
        let fields = axis.fields
        return zoomDelta(point: event.getDoubleValueField(fields.point),
                         fixed: event.getDoubleValueField(fields.fixed),
                         line: event.getIntegerValueField(fields.line))
    }

    static func zoomDelta(point: Double, fixed: Double, line: Int64) -> Double? {
        if point != 0 { return point }
        if fixed != 0 { return fixed }
        return line == 0 ? nil : Double(line)
    }

    static func zoomDelta(_ delta: Double, axis: ScrollWheelAxis,
                          invertVertical: Bool, invertHorizontal: Bool) -> Double {
        switch axis {
        case .vertical: return invertVertical ? -delta : delta
        case .horizontal: return invertHorizontal ? -delta : delta
        }
    }

    /// Moves a vertical-only event to the horizontal axis, keeping its sign
    /// as Shift does.
    static func moveVerticalToHorizontal(_ event: CGEvent) {
        let delta = ScrollWheelAxisDelta(event, axis: .vertical)
        // Line writes can rederive pixel fields; restore the captured precision
        // only after both line axes have been written.
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: delta.line)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: delta.fixedPoint)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: delta.point)
    }

    /// A mouse wheel only turns vertically, so a strip that scrolls only
    /// sideways could not be moved with one. The wheel moves the strip when
    /// nothing around it scrolls down; a list around it keeps the wheel.
    static func wheelMovesStripSideways(stripScrollsHorizontally: Bool, stripScrollsVertically: Bool,
                                        enclosingScrollsVertically: Bool) -> Bool {
        stripScrollsHorizontally && !stripScrollsVertically && !enclosingScrollsVertically
    }

    /// The raw wheel path uses the same redirection as smoothing, then applies
    /// inversion and any speed multiplier to the axes the user will actually scroll.
    static func applyDirection(to event: CGEvent, isContinuous: Bool,
                               invertVertical: Bool, invertHorizontal: Bool,
                               horizontalModifier: ScrollHorizontalModifier?,
                               speedMultiplier: Int = 1,
                               targetsOwnWindow: @autoclosure () -> Bool = false) {
        let redirected = event.getIntegerValueField(.eventSourceUserData) == horizontalRedirectTag
            || (horizontalModifier.map {
                redirectVerticalScroll(event, modifier: $0, targetsOwnWindow: targetsOwnWindow())
            } ?? false)
        // Capture both axes before any set: writing a line delta makes the
        // system rederive its point and fixed-point fields.
        let vertical = ScrollWheelAxisDelta(event, axis: .vertical)
        let horizontal = ScrollWheelAxisDelta(event, axis: .horizontal)
        let plan = ScrollWheelSupport.inversionPlan(
            hasVerticalMovement: vertical.hasMovement,
            hasHorizontalMovement: horizontal.hasMovement,
            shiftRedirectsVertical: !isContinuous && event.flags.contains(.maskShift),
            invertVertical: invertVertical,
            invertHorizontal: invertHorizontal
        )
        let factor = Int64(speedMultiplier)
        let up = vertical.scaled(by: plan.vertical ? -factor : factor)
        let across = horizontal.scaled(by: plan.horizontal ? -factor : factor)
        // Quartz can regenerate both point fields on a line write. Restore
        // precision only for pixel input, redirects, boosts and fractional ticks.
        writeLinear(vertical: up, horizontal: across, to: event, isContinuous: false)
        let restore = isContinuous || redirected || speedMultiplier != 1
        if restore || vertical.line == 0 { up?.writePrecision(to: event, axis: .vertical) }
        if restore || horizontal.line == 0 { across?.writePrecision(to: event, axis: .horizontal) }
    }

    /// The list is front to back in Quartz coordinates. Do not restrict layers:
    /// capture overlays sit above ordinary windows. An external window in front
    /// must stop the search instead of exposing one of our windows behind it.
    static func targetsOwnWindow(in windows: [[String: Any]], at point: CGPoint,
                                 ownProcessID: Int32,
                                 clickThroughWindowIDs: Set<CGWindowID>) -> Bool {
        ScrollWheelTargetCache.windows(in: windows, ownProcessID: ownProcessID,
            clickThroughWindowIDs: clickThroughWindowIDs).first { $0.frame.contains(point) }?.isOwn ?? false
    }

    static func isMouseWheel(_ traits: ScrollWheelEventTraits,
                             secondsSinceLastGesturePhase: TimeInterval?) -> Bool {
        guard traits.isContinuous else { return true }
        switch (traits.momentumPhase, traits.scrollPhase, traits.scrollCount) {
        case (0, 0, 0): return true
        case (0, 0, _):
            // Preserve touch classification across the gap before momentum.
            return secondsSinceLastGesturePhase.map { !($0 <= touchGestureGraceSeconds) } ?? true
        default: return false
        }
    }

    /// Shift redirects a discrete vertical wheel tick sideways above the event tap.
    /// Select the setting for the direction the user will see, while leaving
    /// genuine two-axis events independent.
    static func inversionPlan(hasVerticalMovement: Bool,
                              hasHorizontalMovement: Bool,
                              shiftRedirectsVertical: Bool,
                              invertVertical: Bool,
                              invertHorizontal: Bool) -> ScrollWheelInversionPlan {
        switch (hasVerticalMovement, hasHorizontalMovement) {
        case (true, false):
            return .init(vertical: shiftRedirectsVertical ? invertHorizontal : invertVertical, horizontal: false)
        case (true, true):
            return .init(vertical: invertVertical, horizontal: invertHorizontal)
        case (false, _):
            return .init(vertical: false, horizontal: hasHorizontalMovement && invertHorizontal)
        }
    }
}

// MARK: - Linear scrolling

/// Every notch of a mouse wheel worth the same distance, however fast the
/// wheel spins. macOS keeps its wheel acceleration inside the delta itself,
/// so a fast spin arrives as several lines in one event; capping an event at
/// one notch is what takes it out again. Shared by both wheel taps, so the
/// glide and the raw wheel agree on what a notch is worth.
extension ScrollWheelSupport {
    /// Lines one notch scrolls. The default of three moves a few lines of
    /// text per notch: a long page still goes by quickly, and the line being
    /// read stays on screen.
    static let linesPerNotchRange = 1...10
    static let defaultLinesPerNotch = 3

    /// Lines per notch while linear scrolling applies to this event, or nil
    /// when it is off, uninstalled or the app under the pointer is on its own
    /// exception list. Both wheel taps ask it the same way; the exception
    /// list is only consulted while the feature is on.
    static func linearLinesPerNotch(defaults: UserDefaults, isAvailable: Bool,
                                    isExcepted: () -> Bool) -> Int? {
        guard isAvailable, defaults.bool(forKey: DefaultsKey.linearScrollEnabled), !isExcepted() else {
            return nil
        }
        return sanitizedLinesPerNotch(defaults.integer(forKey: DefaultsKey.linearScrollLines))
    }

    /// Clamps the persisted value to its allowed range (0 or garbage falls
    /// back to the default).
    static func sanitizedLinesPerNotch(_ value: Int) -> Int {
        guard value != 0 else { return defaultLinesPerNotch }
        return min(max(value, linesPerNotchRange.lowerBound), linesPerNotchRange.upperBound)
    }

    /// The notch count of a discrete wheel event. macOS scales every notch by
    /// how fast the wheel turns, in both directions: a slow notch can arrive as
    /// a tenth of a line while its line count still reads one. Any event whose
    /// line count moves is therefore one whole notch; only a high-resolution
    /// wheel's fraction, which leaves the line count at zero, stays a fraction.
    /// Some drivers provide only points, so use those when both line fields
    /// are empty rather than dropping a real wheel event.
    static func discreteTicks(line: Int64, fixedPoint: Double, point: Int64) -> Double {
        if line != 0 { return line > 0 ? 1 : -1 }
        if fixedPoint.isFinite, fixedPoint != 0 { return fixedPoint }
        return Double(point) / pointsPerLine
    }

    /// The notch count of a continuous wheel event, in lines. The point field
    /// is what apps read, so it wins; the fixed-point field already counts
    /// lines and only stands in when the driver left the points empty.
    static func continuousTicks(fixedPointDelta: Double, pointDelta: Double) -> Double {
        guard fixedPointDelta.isFinite, pointDelta.isFinite else { return 0 }
        return pointDelta != 0 ? pointDelta / pointsPerLine : fixedPointDelta
    }

    /// The lines an event scrolls under linear scrolling: at most one notch,
    /// multiplied out. A high-resolution wheel's fraction of a notch stays a
    /// fraction, and the sign is untouched.
    static func linearLines(ticks: Double, linesPerNotch: Int) -> Double {
        guard ticks.isFinite, ticks != 0 else { return 0 }
        return max(-1, min(1, ticks)) * Double(sanitizedLinesPerNotch(linesPerNotch))
    }

    /// The fields to write back into a wheel event under linear scrolling,
    /// plus the fraction of a line to carry into the next event. A discrete
    /// event gets only its line count, since the system rederives the other
    /// two fields from it; a continuous event gets all three, with the point
    /// count kept whole. The carry keeps sub-notch events from being lost and
    /// is dropped on a reversal, like the glide's.
    static func linearDelta(_ delta: ScrollWheelAxisDelta,
                            isContinuous: Bool,
                            linesPerNotch: Int,
                            speedMultiplier: Int = 1,
                            carry: Double) -> (delta: ScrollWheelAxisDelta, carry: Double) {
        // Quantise once in the receiver's units, then return the residual in lines.
        let lines = delta.cappedLines(continuous: isContinuous, linesPerNotch: linesPerNotch)
            * Double(speedMultiplier)
        let units = isContinuous ? pointsPerLine : 1
        let residual = SmoothScrollSupport.carry(carry, continuing: lines)
        let step = SmoothScrollSupport.wholePixels(lines * units, carry: residual * units)
        let delivered = step.pixels / units
        return (.init(line: Int64(delivered),
                      point: isContinuous ? Int64(step.pixels) : 0,
                      fixedPoint: isContinuous ? delivered : 0), step.carry / units)
    }

    // A false result means the event moved neither axis far enough to emit.
    static func applyLinear(to event: CGEvent, continuous: Bool, lines: Int, speed: Int,
                            verticalCarry: inout Double, horizontalCarry: inout Double) -> Bool {
        func quantize(_ input: ScrollWheelAxisDelta, _ carry: inout Double) -> ScrollWheelAxisDelta {
            let result = linearDelta(input, isContinuous: continuous, linesPerNotch: lines,
                                     speedMultiplier: speed, carry: carry)
            carry = result.carry
            return result.delta
        }

        let y = ScrollWheelAxisDelta(event, axis: .vertical)
        let x = ScrollWheelAxisDelta(event, axis: .horizontal)
        let up = quantize(y, &verticalCarry)
        let across = quantize(x, &horizontalCarry)
        // A change of units can turn an existing fraction into whole pixels.
        // Check both results for emission, but only write axes with fresh input.
        guard !y.hasMovement && !x.hasMovement || up.hasMovement || across.hasMovement else { return false }
        writeLinear(vertical: y.hasMovement ? up : nil, horizontal: x.hasMovement ? across : nil,
                    to: event, isContinuous: continuous)
        return true
    }

    /// Writes linear scrolling's fields into a wheel event; an axis passed as
    /// nil did not move and is left alone. Both line counts go in first,
    /// since a line write can rederive the pixel fields; a continuous event's
    /// point and fixed-point counts follow once both lines are set.
    static func writeLinear(vertical: ScrollWheelAxisDelta?, horizontal: ScrollWheelAxisDelta?,
                            to event: CGEvent, isContinuous: Bool) {
        if let vertical { event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: vertical.line) }
        if let horizontal { event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: horizontal.line) }
        guard isContinuous else { return }
        vertical?.writePrecision(to: event, axis: .vertical)
        horizontal?.writePrecision(to: event, axis: .horizontal)
    }
}

// MARK: - Modifier-held scroll speed

/// Hold a key while rolling the mouse wheel to multiply how far each tick
/// travels (issue #521). Shared by both wheel taps so the glide and the raw
/// wheel agree; trackpads stay out through the usual wheel classification.
extension ScrollWheelSupport {
    /// How many times farther a modifier-held notch scrolls. The top end is
    /// high enough for long documents; the default stays a small boost.
    static let speedMultiplierRange = 2...15
    static let defaultSpeedMultiplier = 3

    static func sanitizedSpeedMultiplier(_ value: Int) -> Int {
        guard value != 0 else { return defaultSpeedMultiplier }
        return min(max(value, speedMultiplierRange.lowerBound), speedMultiplierRange.upperBound)
    }
}

/// Opt-in modifier-held scroll speed. Resolved the same way direction
/// preferences are, so raw and smoothed wheels honour hub removal identically.
struct ScrollSpeedPreferences {
    let modifier: ScrollHorizontalModifier?
    let multiplier: Int

    init(isAvailable: Bool, boolFor: (String) -> Bool, stringFor: (String) -> String?,
         intFor: (String) -> Int) {
        if isAvailable, boolFor(DefaultsKey.scrollSpeedEnabled) {
            modifier = stringFor(DefaultsKey.scrollSpeedModifier)
                .flatMap(ScrollHorizontalModifier.init(rawValue:)) ?? .option
            multiplier = ScrollWheelSupport.sanitizedSpeedMultiplier(
                intFor(DefaultsKey.scrollSpeedMultiplier))
        } else {
            modifier = nil
            multiplier = ScrollWheelSupport.defaultSpeedMultiplier
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.init(isAvailable: AppFeature.scrollSpeed.isAvailable(in: defaults),
                  boolFor: { defaults.bool(forKey: $0) },
                  stringFor: { defaults.string(forKey: $0) },
                  intFor: { defaults.integer(forKey: $0) })
    }

    /// The horizontal modifier is the one active for this app. It takes priority
    /// on vertical-only ticks. Resolve the target only for a real speed shortcut.
    func matchingModifier(for event: CGEvent, horizontalModifier: ScrollHorizontalModifier?,
                          isExcepted: @autoclosure () -> Bool,
                          targetsOwnWindow: @autoclosure () -> Bool) -> ScrollHorizontalModifier? {
        guard let modifier, modifier.isHeldAlone(in: event.flags) else { return nil }
        // Native horizontal movement (including diagonals) never needs
        // conversion. Only inspect the vertical axis if speed can claim it.
        let horizontal = ScrollWheelAxisDelta(event, axis: .horizontal)
        guard horizontal.hasMovement ||
                (horizontalModifier != modifier && ScrollWheelAxisDelta(event, axis: .vertical).hasMovement)
        else { return nil }
        return isExcepted() || targetsOwnWindow() ? nil : modifier
    }
}

// MARK: - HID stage

/// The wheel events that came in at the HID stage, told apart from those
/// posted further down the event path.
///
/// Both wheel taps sit at the annotated stage, which also sees scroll posted
/// at the session tap. That is where Screen Sharing, Apple Remote Desktop and
/// VNC post the controlling computer's scrolling, trackpad included, as
/// phaseless pixel events that read as a mouse wheel. Taps at the HID stage
/// never saw them, so they were never turned, capped or smoothed here; the
/// controlling computer already scrolled them its own way.
///
/// A hardware event carries source process id 0 and can only come in at the
/// HID stage, so it always counts. A posted one counts when the HID tap noted
/// its timestamp, which it keeps on its way down. Both readings are compared
/// as nanoseconds: at the HID stage a hardware event reads in mach ticks, a
/// posted one in nanoseconds (`EventTimestamp`, #1689). Events overtake one
/// another between the stages, so the last few hundred are kept rather than
/// only the newest.
struct ScrollWheelHIDStageLedger {
    static let capacity = 256
    /// A posted event reads the same at both stages; the slack only covers
    /// a rounding the system might do differently, and is far below the
    /// time between two wheel events.
    static let tolerance: UInt64 = 1_000

    /// False while no HID tap is noting anything. Every event then counts as
    /// having come through, so a tap that could not be created leaves the
    /// wheel features working for local input rather than off.
    var isWatching = false
    private var timestamps = [UInt64](repeating: 0, count: capacity)
    private var next = 0

    /// `raw` is the timestamp as the tap reads it, in either unit.
    mutating func note(_ raw: UInt64, nowTicks: UInt64 = mach_absolute_time(),
                       timebase: EventTimestamp.Timebase = EventTimestamp.machTimebase) {
        timestamps[next] = EventTimestamp.nanoseconds(raw: raw, nowTicks: nowTicks, timebase: timebase)
        next = (next + 1) % Self.capacity
    }

    func passed(_ raw: UInt64, sourceProcessID: Int64, nowTicks: UInt64 = mach_absolute_time(),
                timebase: EventTimestamp.Timebase = EventTimestamp.machTimebase) -> Bool {
        guard isWatching else { return true }
        guard sourceProcessID != 0 else { return true }
        guard raw != 0 else { return false }
        let nanoseconds = EventTimestamp.nanoseconds(raw: raw, nowTicks: nowTicks, timebase: timebase)
        // Walk backwards through the ring. Compare absolute distances without
        // constructing an overflowing range near UInt64.max.
        var cursor = next
        for _ in timestamps.indices {
            if cursor == 0 { cursor = timestamps.endIndex }
            cursor -= 1
            let candidate = timestamps[cursor]
            if candidate == 0 { continue }
            let gap = max(candidate, nanoseconds) - min(candidate, nanoseconds)
            if gap <= Self.tolerance { return true }
        }
        return false
    }

    mutating func reset() {
        isWatching = false
        timestamps = [UInt64](repeating: 0, count: Self.capacity)
        next = 0
    }
}

/// One bounded WindowServer snapshot. Re-hit-testing its front-to-back windows
/// avoids treating an overlapping front window as part of the last target's
/// rectangle. A stationary pointer still refreshes every half second.
final class ScrollWheelTargetCache {
    // Match per-app pointer exceptions without extending freshness on cache hits.
    private static let resolveLifetime: TimeInterval = 0.5

    struct OwnWindow: Equatable {
        let id: CGWindowID
        var frame: CGRect
        var visible: Bool
        var alpha: Double
        var ignoresMouseEvents: Bool
        var level: Int
    }

    struct Window {
        let frame: CGRect
        let isOwn: Bool
    }

    private struct Snapshot {
        let hit: Window?
        let blockers: [CGRect]
        let point: CGPoint
        let resolvedAt: TimeInterval

        init(windows: [Window], point: CGPoint, resolvedAt: TimeInterval) {
            self.point = point
            self.resolvedAt = resolvedAt
            // Only windows above the hit can invalidate it as the pointer moves.
            guard let index = windows.firstIndex(where: { $0.frame.contains(point) }) else {
                hit = nil
                blockers = []
                return
            }
            hit = windows[index]
            blockers = windows[..<index].map(\.frame)
        }

        func holds(_ point: CGPoint, now: TimeInterval) -> Bool {
            guard (0..<ScrollWheelTargetCache.resolveLifetime).contains(now - resolvedAt) else { return false }
            if self.point == point { return true }
            return hit?.frame.contains(point) == true && !blockers.contains { $0.contains(point) }
        }

        var isOwn: Bool { hit?.isOwn == true }
    }

    private let lock = NSLock()
    private let ownProcessID: Int32
    private let now: () -> TimeInterval
    private let lookup: () -> [[String: Any]]
    private var enabled = false
    private var generation: UInt64 = 0
    private var ownWindows: [OwnWindow] = []
    private var orderedWindowIDs: [CGWindowID] = []
    private var snapshot: Snapshot?
    private var ignored = Set<CGWindowID>()

    var clickThroughWindowIDs: Set<CGWindowID> {
        lock.withLock { ignored }
    }

    init(ownProcessID: Int32, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         lookup: @escaping () -> [[String: Any]] = WindowServerSupport.onScreenWindowInfo) {
        self.ownProcessID = ownProcessID
        self.now = now
        self.lookup = lookup
    }

    func setEnabled(_ enabled: Bool) {
        lock.withLock {
            guard self.enabled != enabled else { return }
            self.enabled = enabled
            generation &+= 1
            snapshot = nil
            if !enabled {
                ignored.removeAll()
                ownWindows = []
                orderedWindowIDs = []
            }
        }
    }

    /// Publishing unchanged AppKit state must not flush a wheel burst's cache.
    func update(ownWindows: [OwnWindow], orderedWindowIDs: [CGWindowID]) {
        lock.withLock {
            guard enabled, self.ownWindows != ownWindows || self.orderedWindowIDs != orderedWindowIDs else { return }
            ignored = Set(ownWindows.lazy.filter(\.ignoresMouseEvents).map(\.id))
            self.ownWindows = ownWindows
            self.orderedWindowIDs = orderedWindowIDs
            generation &+= 1
            snapshot = nil
        }
    }

    func contains(_ point: CGPoint) -> Bool {
        // WindowServer work happens outside the lock. Retry an invalidated read
        // once; continuous window changes leave this tick untouched rather than
        // publishing a stale target or making the tap wait for the main thread.
        for _ in 0..<2 {
            let time = now()
            let state = lock.withLock { () -> (answer: Bool?, generation: UInt64, clickThrough: Set<CGWindowID>) in
                guard enabled else { return (false, generation, []) }
                if let snapshot, snapshot.holds(point, now: time) { return (snapshot.isOwn, generation, []) }
                return (nil, generation, ignored)
            }
            if let answer = state.answer { return answer }
            let windows = Self.windows(in: lookup(), ownProcessID: ownProcessID,
                                       clickThroughWindowIDs: state.clickThrough)
            let resolved = Snapshot(windows: windows, point: point, resolvedAt: time)
            let answer = lock.withLock { () -> Bool? in
                guard enabled else { return false }
                guard generation == state.generation else { return nil }
                snapshot = resolved
                return resolved.isOwn
            }
            if let answer { return answer }
        }
        return true
    }

    static func windows(in windows: [[String: Any]], ownProcessID: Int32,
                        clickThroughWindowIDs: Set<CGWindowID>) -> [Window] {
        var visible: [Window] = []
        visible.reserveCapacity(windows.count)
        for row in windows {
            let opacity = (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            guard opacity > 0, let rect = WindowServerSupport.bounds(from: row) else { continue }
            let owner = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
            if owner == ownProcessID,
               let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
               clickThroughWindowIDs.contains(id) { continue }
            visible.append(Window(frame: rect, isOwn: owner == ownProcessID))
        }
        return visible
    }
}
