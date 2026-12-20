// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20.
// Modified by YQ Software Solutions on 2026-12-20. Reworked edge splits, drag classification, title bar restoration and button tracking.

import CoreGraphics
import Foundation

struct WindowGestureResizeEdges: OptionSet, Equatable {
    let rawValue: Int

    static let left = WindowGestureResizeEdges(rawValue: 1 << 0)
    static let right = WindowGestureResizeEdges(rawValue: 1 << 1)
    static let top = WindowGestureResizeEdges(rawValue: 1 << 2)
    static let bottom = WindowGestureResizeEdges(rawValue: 1 << 3)
}

/// Whether a press is still undecided, already moving a window, or none of
/// the two.
enum WindowGestureState: Equatable {
    case idle
    case pending
    case active
}

/// What the pointer tap saw, reduced to the facts the decision needs.
/// `tracked` means the event belongs to the button that started the press.
enum WindowGestureInput: Equatable {
    case buttonDown(sameButton: Bool, chordMatched: Bool)
    case buttonDragged(tracked: Bool, pastSlop: Bool)
    case buttonUp(tracked: Bool)
    case otherEvent
    /// The system switched the tap off. Unlike every other input this one does
    /// not mean the press is still under way: while the tap was off its events
    /// went straight to the app, so whether the button is still down has to be
    /// asked separately.
    case tapDisabled(buttonStillDown: Bool)
    case accessibilityLost
}

/// What the tap does with the event it is holding.
enum WindowGestureDecision: Equatable {
    /// Hand the event back to the system untouched.
    case passThrough
    /// Take custody of the press while it is still undecided.
    case arm
    /// Keep the press: the pointer has not moved enough to mean a gesture.
    case hold
    /// The press became a window gesture.
    case promote
    /// Keep driving the window with this movement.
    case applyMove
    /// Last movement of the gesture.
    case applyFinish
    /// The press was only a click: give the held press back, then the release.
    case replayThenPass
    /// Give the held press back and let this event through as well.
    case flushThenPass
    /// Forget the gesture without giving anything back.
    case dropState
    /// A new press arrived over a stale one: forget it and judge this event
    /// as if nothing were pending.
    case restartAsIdle
    /// A second button went down while the first press was still held: give
    /// that press back, since its own release is still coming, then judge
    /// this event as if nothing were pending.
    case flushThenRestart
}

enum WindowGestureSupport {
    static let defaultModifiers: GlobalShortcutModifiers = [.control, .command]
    static let moveModifierMask: GlobalShortcutModifiers = [.control, .option, .command]

    /// How far the pointer may wander between press and release and still
    /// count as a plain click. Below it the press is handed back to the app
    /// untouched, so a modifier click keeps working everywhere; past it the
    /// press becomes a window gesture. Deliberately its own constant: tuning
    /// one pointer feature must never move another.
    static let dragSlop: CGFloat = 6

    static func exceedsDragSlop(from origin: CGPoint, to point: CGPoint) -> Bool {
        let dx = point.x - origin.x
        let dy = point.y - origin.y
        return (dx * dx + dy * dy).squareRoot() > dragSlop
    }

    /// The whole custody rule in one pure function, so every path that takes
    /// or returns a press is provable without Accessibility, a tap or a
    /// window. A press is only ever kept while it may still become a gesture,
    /// and a press that never became one is always given back exactly once.
    static func decide(state: WindowGestureState,
                       input: WindowGestureInput) -> WindowGestureDecision {
        // Only an undecided press can be returned to the application.
        switch (input, state) {
        case (.buttonDown(_, true), .idle): return .arm
        case (.buttonDown(true, _), .pending): return .restartAsIdle
        case (.buttonDown(false, _), .pending): return .flushThenRestart

        case (.buttonDragged(true, let moved), .pending): return moved ? .promote : .hold
        case (.buttonDragged(true, _), .active): return .applyMove
        case (.buttonUp(true), .pending): return .replayThenPass
        case (.buttonUp(true), .active): return .applyFinish

        // If the release already went through, replay would leave a button down.
        case (.tapDisabled(false), .pending),
             (.tapDisabled, .active), (.accessibilityLost, .active): return .dropState
        case (_, .pending): return .flushThenPass
        case (_, .idle), (_, .active): return .passThrough
        }
    }

    static var defaultModifierStorageValue: String {
        storageValue(for: defaultModifiers)
    }

    /// Invalid or empty values fall back to a deliberate two-key gesture. A
    /// primary modifier is required so Shift by itself can never take over
    /// ordinary range selection and text dragging throughout the system.
    static func modifiers(from storedValue: String?) -> GlobalShortcutModifiers {
        let fields = storedValue?.split(separator: "+") ?? []
        let move = (parseModifiers(fields) ?? []).intersection(moveModifierMask)
        return move.hasPrimaryModifier ? move : defaultModifiers
    }

    // Move settings skip empty fields. A directional binding must validate every field.
    fileprivate static func parseModifiers(_ fields: [Substring]) -> GlobalShortcutModifiers? {
        var result: GlobalShortcutModifiers = []
        for field in fields {
            guard let key = modifierNames[field] else { return nil }
            result.formUnion(key)
        }
        return result
    }

    private static let modifierNames: [Substring: GlobalShortcutModifiers] = [
        "option": .option, "command": .command, "control": .control, "shift": .shift,
    ]

    static func storageValue(for modifiers: GlobalShortcutModifiers) -> String {
        let sanitized = modifiers.intersection(moveModifierMask)
        let resolved = sanitized.hasPrimaryModifier ? sanitized : defaultModifiers
        return resolved.storageTokens.joined(separator: "+")
    }

    static func resizeModifiers(from moveModifiers: GlobalShortcutModifiers) -> GlobalShortcutModifiers {
        moveModifiers.intersection(moveModifierMask).union(.shift)
    }

    static func modifiersMatch(eventFlags: CGEventFlags,
                               expected: GlobalShortcutModifiers) -> Bool {
        GlobalShortcutModifiers(cgFlags: eventFlags) == expected.intersection(.validMask)
    }

    static func movedOrigin(from original: CGPoint,
                            pointerStart: CGPoint,
                            pointerNow: CGPoint) -> CGPoint {
        CGPoint(x: original.x + pointerNow.x - pointerStart.x,
                y: original.y + pointerNow.y - pointerStart.y)
    }

    /// Divides the window into nine intuitive regions. Corners resize in two
    /// axes and edge regions in one. The center chooses its nearest edge, so
    /// resizing from anywhere in the window always has a visible result.
    static func resizeEdges(at point: CGPoint, in frame: CGRect) -> WindowGestureResizeEdges {
        guard frame.width > 0, frame.height > 0 else { return [] }
        typealias Edge = WindowGestureResizeEdges
        func axis(_ offset: CGFloat, _ length: CGFloat, _ low: Edge, _ high: Edge)
            -> (zone: Edge, closest: Edge, distance: CGFloat) {
            let x = min(max(offset, 0), length)
            let zone: Edge = x < length / 3 ? low : x > length * 2 / 3 ? high : []
            return x <= length - x ? (zone, low, x) : (zone, high, length - x)
        }
        let x = axis(point.x - frame.minX, frame.width, .left, .right)
        let y = axis(point.y - frame.minY, frame.height, .top, .bottom)
        let zone = x.zone.union(y.zone)
        if !zone.isEmpty { return zone }
        // Stable ties prefer the horizontal axis, then the smaller coordinate.
        return y.distance < x.distance ? y.closest : x.closest
    }

    /// AX window coordinates use a top-left origin. Resizing a top or left
    /// edge therefore moves the origin while keeping the opposite edge fixed.
    /// The minimum is only a safety floor; apps remain free to enforce a
    /// larger minimum through Accessibility.
    static func resizedFrame(from original: CGRect,
                             pointerStart: CGPoint,
                             pointerNow: CGPoint,
                             edges: WindowGestureResizeEdges,
                             minimumSize: CGSize = CGSize(width: 120, height: 80)) -> CGRect {
        func length(_ initial: CGFloat, _ delta: CGFloat, _ floor: CGFloat,
                    _ start: WindowGestureResizeEdges, _ end: WindowGestureResizeEdges) -> CGFloat {
            guard edges.contains(start) || edges.contains(end) else { return initial }
            let growth = edges.contains(start) ? -delta : delta
            return max(floor, abs(initial) + growth)
        }
        let size = CGSize(
            width: length(original.size.width, pointerNow.x - pointerStart.x, minimumSize.width, .left, .right),
            height: length(original.size.height, pointerNow.y - pointerStart.y, minimumSize.height, .top, .bottom))
        let position = anchoredOrigin(original: original, requestedOrigin: original.origin,
                                      acceptedSize: size, edges: edges)
        return CGRect(origin: position, size: size)
    }

    /// Reanchors the far edge after an app applies a larger minimum size than
    /// the requested frame. Right and bottom resizing keep the original origin;
    /// left and top resizing derive it from the size the app actually accepted.
    static func anchoredOrigin(original: CGRect,
                               requestedOrigin: CGPoint,
                               acceptedSize: CGSize,
                               edges: WindowGestureResizeEdges) -> CGPoint {
        var origin = requestedOrigin
        if edges.contains(.left) {
            origin.x = original.maxX - acceptedSize.width
        }
        if edges.contains(.top) {
            origin.y = original.maxY - acceptedSize.height
        }
        return origin
    }

    /// Returns no position mutation for the right and bottom edges. Keeping
    /// that distinction explicit prevents Accessibility from publishing an
    /// unnecessary intermediate frame during continuous resizing.
    static func anchoredOriginIfNeeded(original: CGRect,
                                       requestedOrigin: CGPoint,
                                       acceptedSize: CGSize,
                                       edges: WindowGestureResizeEdges) -> CGPoint? {
        guard edges.contains(.left) || edges.contains(.top) else { return nil }
        return anchoredOrigin(original: original,
                              requestedOrigin: requestedOrigin,
                              acceptedSize: acceptedSize,
                              edges: edges)
    }
}

/// Actions triggered by the hold-shortcut pointer wheel.
enum WindowDirectionalAction: Equatable {
    case leftHalf
    case rightHalf
    case topHalf
    case bottomHalf
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case maximize
    case minimize

    var layoutAction: WindowLayoutAction? {
        switch self {
        case .leftHalf: return .leftHalf
        case .rightHalf: return .rightHalf
        case .topHalf: return .topHalf
        case .bottomHalf: return .bottomHalf
        case .topLeft: return .topLeft
        case .topRight: return .topRight
        case .bottomLeft: return .bottomLeft
        case .bottomRight: return .bottomRight
        case .maximize: return .maximize
        case .minimize: return nil
        }
    }
}

/// Pure direction and special-action selection for the hold-shortcut pointer layout mode.
enum WindowDirectionalGestureSupport {
    static let activationDistance: CGFloat = 28

    static func appKitPoint(fromQuartz point: CGPoint, menuBarScreenTopY: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: menuBarScreenTopY - point.y)
    }

    static func action(from origin: CGPoint,
                       to point: CGPoint,
                       activationDistance: CGFloat = activationDistance) -> WindowDirectionalAction? {
        let dx = point.x - origin.x
        let dy = point.y - origin.y
        guard hypot(dx, dy) >= activationDistance else { return nil }

        // Store each transition at the far boundary of its sector. Comparing
        // thresholds directly keeps exact half-sector ties in the next sector.
        let angle = atan2(dy, dx) * 180 / CGFloat.pi
        let bearing = angle < 0 ? angle + 360 : angle
        return sectors.first { bearing < $0.end }?.action ?? .rightHalf
    }

    private static let sectors: [(end: CGFloat, action: WindowDirectionalAction)] = [
        (22.5, .rightHalf), (67.5, .topRight), (112.5, .topHalf), (157.5, .topLeft),
        (202.5, .leftHalf), (247.5, .bottomLeft), (292.5, .bottomHalf), (337.5, .bottomRight),
    ]

    /// Holding the ring open keeps keys auto-repeating. Those repeats must not
    /// force maximize/minimize, or the default ⌃⌥Space binding fights the
    /// pointer aim (#1566). The event is still swallowed so repeats do not
    /// leak to the front app.
    static func shouldApplyKeyboardManualOverride(isAutorepeat: Bool) -> Bool {
        !isAutorepeat
    }
}

enum WindowEdgeDragClassification: Equatable {
    case waiting
    case moving
    case resizing
    case unrelated
}

struct WindowEdgeSnapScreen: Equatable {
    let frame: CGRect
    let visibleFrame: CGRect
}

/// The eight drop zones around the screen: four corners and four edges, each
/// edge holding one or more areas. Raw values are persisted, so they stay
/// stable even if the visual arrangement changes later.
enum WindowEdgeSnapZone: String, CaseIterable {
    case topLeft, top, topRight
    case left, right
    case bottomLeft, bottom, bottomRight

    /// What the area does until someone picks another placement for it.
    var defaultAction: WindowLayoutAction {
        switch self {
        case .topLeft: return .topLeft
        case .top: return .maximize
        case .topRight: return .topRight
        case .left: return .leftHalf
        case .right: return .rightHalf
        case .bottomLeft: return .bottomLeft
        case .bottom: return .bottomHalf
        case .bottomRight: return .bottomRight
        }
    }

    /// The top and bottom edges split into areas side by side, the left and
    /// right edges into areas stacked from top to bottom. A corner is always
    /// one area.
    var isHorizontalEdge: Bool { self == .top || self == .bottom }
    var isVerticalEdge: Bool { self == .left || self == .right }

    var maximumParts: Int {
        isHorizontalEdge || isVerticalEdge ? WindowEdgeSnapLayout.maximumParts : 1
    }

    static let allEnabled = Set(allCases)

    static func disabledZones(from storedValue: String?) -> Set<WindowEdgeSnapZone> {
        guard let storedValue else { return [] }
        return Set(storedValue.split(separator: ",").compactMap {
            WindowEdgeSnapZone(rawValue: $0.trimmingCharacters(in: .whitespaces))
        })
    }

    static func disabledZonesStorageValue(_ zones: Set<WindowEdgeSnapZone>) -> String {
        allCases.filter(zones.contains).map(\.rawValue).joined(separator: ",")
    }

    static func enabledZones(from storedValue: String?) -> Set<WindowEdgeSnapZone> {
        allEnabled.subtracting(disabledZones(from: storedValue))
    }
}

/// The placements a drop area can use, in the families Settings lists them
/// in. Each one fills a fixed part of the screen, so a drag can preview it.
/// Center, full screen, restore and the display moves depend on the window or
/// leave the screen, so they are left out.
enum WindowEdgeSnapPlacementGroup: CaseIterable {
    case halves, thirds, quarterRows, quarterColumns, sixths, corners, other

    var actions: [WindowLayoutAction] {
        switch self {
        case .halves:
            return [.leftHalf, .rightHalf, .topHalf, .bottomHalf, .centerHalf]
        case .thirds:
            return [.leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds, .centerTwoThirds,
                    .topThird, .middleThird, .bottomThird, .topTwoThirds, .bottomTwoThirds]
        case .quarterRows:
            return [.topQuarter, .upperMiddleQuarter, .lowerMiddleQuarter, .bottomQuarter]
        case .quarterColumns:
            return [.leftQuarter, .leftMiddleQuarter, .rightMiddleQuarter, .rightQuarter]
        case .sixths:
            return [.topLeftSixth, .topCenterSixth, .topRightSixth,
                    .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth]
        case .corners:
            return [.topLeft, .topRight, .bottomLeft, .bottomRight]
        case .other:
            return [.maximize, .marginMaximize]
        }
    }

    func title(_ text: WindowLayoutFeatureStrings) -> String {
        switch self {
        case .halves: return text.halves
        case .thirds: return text.thirds
        case .quarterRows: return text.quarterRows
        case .quarterColumns: return text.quarterColumns
        case .sixths: return text.sixths
        case .corners: return text.corners
        case .other: return text.other
        }
    }

    static let placements = Set(allCases.flatMap(\.actions))
}

/// What each drop area does. A corner holds one placement, and a straight
/// edge holds one for each area it is split into, from left to right or from
/// top to bottom. Only areas changed from their default are stored, as
/// `zone=action` entries with `+` between the areas of a split edge.
struct WindowEdgeSnapLayout: Equatable {
    static let maximumParts = 4
    static let standard = WindowEdgeSnapLayout()

    private var changed: [WindowEdgeSnapZone: [WindowLayoutAction]] = [:]

    init() {}

    /// An entry with an unknown zone or placement, a placement an area cannot
    /// use or too many areas is dropped, so that zone keeps its default and a
    /// value written by a newer version never breaks the others.
    init(storageValue: String?) {
        guard let storageValue else { return }
        for entry in storageValue.split(separator: ",") {
            guard let separator = entry.firstIndex(of: "=") else { continue }
            let name = entry[..<separator].trimmingCharacters(in: .whitespaces)
            guard let zone = WindowEdgeSnapZone(rawValue: name) else { continue }
            let value = entry[entry.index(after: separator)...]
            guard let actions = Self.decode(value, for: zone) else { continue }
            set(actions, for: zone)
        }
    }

    // A partial or oversized assignment must leave any earlier assignment intact.
    private static func decode(_ value: Substring, for zone: WindowEdgeSnapZone) -> [WindowLayoutAction]? {
        var parts: [WindowLayoutAction] = []
        for field in value.split(separator: "+", omittingEmptySubsequences: false) {
            guard parts.count < zone.maximumParts,
                  let action = WindowLayoutAction(rawValue: field.trimmingCharacters(in: .whitespaces))
            else { return nil }
            parts.append(action)
        }
        return accepts(parts, for: zone) ? parts : nil
    }

    var storageValue: String {
        WindowEdgeSnapZone.allCases.compactMap { zone in
            changed[zone].map { zone.rawValue + "=" + $0.map(\.rawValue).joined(separator: "+") }
        }.joined(separator: ",")
    }

    func actions(for zone: WindowEdgeSnapZone) -> [WindowLayoutAction] {
        changed[zone] ?? [zone.defaultAction]
    }

    /// The placement at a point along the edge between its corners, given as
    /// a fraction from its left or top end.
    func action(for zone: WindowEdgeSnapZone, along fraction: CGFloat) -> WindowLayoutAction {
        let actions = actions(for: zone)
        let position = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        let index = Int((position * CGFloat(actions.count)).rounded(.down))
        return actions[min(index, actions.count - 1)]
    }

    mutating func setAction(_ action: WindowLayoutAction, for zone: WindowEdgeSnapZone, part: Int) {
        // Replacing one part preserves the validated split and every other placement.
        guard WindowEdgeSnapPlacementGroup.placements.contains(action) else { return }
        var split = actions(for: zone)
        guard split.indices.contains(part), split[part] != action else { return }
        split[part] = action
        set(split, for: zone)
    }

    /// A split edge starts with the screen's equal columns along the top or
    /// bottom, or its equal rows along a side, so each area places the window
    /// in the column or row it sits on. Going back to one area brings the
    /// default back, and picking the count an edge already has keeps its
    /// placements.
    mutating func setPartCount(_ count: Int, for zone: WindowEdgeSnapZone) {
        guard (1...zone.maximumParts).contains(count), count != actions(for: zone).count else { return }
        let columns: [[WindowLayoutAction]] = [
            [.leftHalf, .rightHalf], [.leftThird, .centerThird, .rightThird],
            [.leftQuarter, .leftMiddleQuarter, .rightMiddleQuarter, .rightQuarter]
        ]
        let rows: [[WindowLayoutAction]] = [
            [.topHalf, .bottomHalf], [.topThird, .middleThird, .bottomThird],
            [.topQuarter, .upperMiddleQuarter, .lowerMiddleQuarter, .bottomQuarter]
        ]
        let splits = zone.isHorizontalEdge ? columns : rows
        set(count == 1 ? [zone.defaultAction] : splits[count - 2], for: zone)
    }

    /// Where a placement puts a window on a 16:10 screen, as fractions of it
    /// measured from the top left, for the map in Settings to draw.
    static func previewRect(for action: WindowLayoutAction) -> CGRect {
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let rect = WindowLayoutGeometry.rect(for: action, current: screen, visibleFrame: screen)
        return CGRect(x: rect.minX / screen.width,
                      y: (screen.maxY - rect.maxY) / screen.height,
                      width: rect.width / screen.width,
                      height: rect.height / screen.height)
    }

    private mutating func set(_ actions: [WindowLayoutAction], for zone: WindowEdgeSnapZone) {
        changed[zone] = actions == [zone.defaultAction] ? nil : actions
    }

    private static func accepts(_ actions: [WindowLayoutAction], for zone: WindowEdgeSnapZone) -> Bool {
        !actions.isEmpty && actions.count <= zone.maximumParts
            && actions.allSatisfy(WindowEdgeSnapPlacementGroup.placements.contains)
    }
}

struct WindowEdgeSnapTarget: Equatable {
    let zone: WindowEdgeSnapZone
    let action: WindowLayoutAction
    let frame: CGRect
    let visibleFrame: CGRect
}

/// The pointer's recent path during a drag, kept just long enough to tell
/// how fast it is moving. One event can follow another by a millisecond, so
/// speed is read over a short span rather than between two events.
struct WindowEdgeSnapPointerTrail {
    /// How far back the speed reaches.
    static let span: TimeInterval = 0.05
    /// The least time a reading divides by. A mouse can report every
    /// millisecond, and the point it nudges while its button comes up must
    /// not read as a crossing.
    static let minimumSpan: TimeInterval = 0.02
    /// A pointer with no event for this long has stopped, whatever its last
    /// speed was.
    static let stillAfter: TimeInterval = 0.1
    /// The most samples kept. The span ages samples out only while event
    /// times move on, and this covers it even at 8000 Hz polling.
    static let capacity = 512

    private var samples: [(time: TimeInterval, point: CGPoint)] = []

    /// When the newest sample was taken, or nil while the trail is empty.
    var lastTime: TimeInterval? { samples.last?.time }

    mutating func append(_ point: CGPoint, at time: TimeInterval) {
        if let previous = samples.last {
            let gap = time - previous.time
            if gap < 0 {
                reset()
            } else if gap >= Self.stillAfter {
                samples = [(time - Self.minimumSpan, previous.point)]
            }
        }
        // Keep one sample spanning the cutoff. Trim in one batch even if
        // many high-frequency events expired between callbacks.
        var discard = max(0, samples.count + 1 - Self.capacity)
        while discard + 1 < samples.count && time - samples[discard + 1].time >= Self.span {
            discard += 1
        }
        if discard > 0 { samples.removeFirst(discard) }
        samples.append((time, point))
    }

    mutating func reset() {
        samples.removeAll()
    }

    /// Points per second, in the coordinates the points were given in.
    func velocity(at now: TimeInterval) -> CGVector {
        guard samples.count > 1, let last = samples.last, let first = samples.first,
              now - last.time < Self.stillAfter else { return .zero }
        let elapsed = max(last.time - first.time, Self.minimumSpan)
        return CGVector(dx: (last.point.x - first.point.x) / elapsed,
                        dy: (last.point.y - first.point.y) / elapsed)
    }
}

enum WindowEdgeSnapSystemDrag {
    case idle, watchingOption, claimed
}

enum WindowEdgeSnapSupport {
    static let activationDistance: CGFloat = 12
    static let resizeCornerDistance: CGFloat = 12
    static let resizeEdgeDistance: CGFloat = 5
    /// Points per second across an edge, above which the pointer is passing
    /// rather than aiming. Tuned by hand against macOS tiling.
    static let crossingSpeed: CGFloat = 400
    static let desktopAndDockSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension"
    )!
    private static let movementThreshold: CGFloat = 2
    private static let sizeTolerance: CGFloat = 2

    static var isSystemTilingEnabled: Bool { systemTilingEnabledForDrag() }

    static func systemTilingEnabledForDrag(optionHeld: Bool = false) -> Bool {
        guard #available(macOS 15.0, *),
              let defaults = UserDefaults(suiteName: "com.apple.WindowManager") else { return false }
        return systemTilingEnabled(
            valueFor: { key in
                guard defaults.object(forKey: key) != nil else { return nil }
                return defaults.bool(forKey: key)
            },
            displaysSpan: displaysSpan(spacesPreference("spans-displays")),
            optionHeld: optionHeld
        )
    }

    /// The system's edge tiling choices arrive enabled when their preference
    /// has never been written. Keeping this pure makes the conflict gate
    /// testable without changing somebody's desktop settings.
    ///
    /// When displays span (Separate Spaces off) those switches are greyed
    /// out and the system's own tiling is inert, even if a key was written
    /// as enabled. The warning's instruction is unreachable then (issue #1079).
    static func systemTilingEnabled(valueFor: (String) -> Bool?,
                                    displaysSpan: Bool = false,
                                    optionHeld: Bool = false) -> Bool {
        if displaysSpan { return false }
        let edgeDrag = valueFor("EnableTilingByEdgeDrag") ?? true
        let topDrag = valueFor("EnableTopTilingByEdgeDrag") ?? true
        return edgeDrag || topDrag || (optionHeld && (valueFor("EnableTilingOptionAccelerator") ?? true))
    }

    /// Separate Spaces off is the only configuration where displays span.
    /// An absent preference is Apple's default: one Space per display.
    static func displaysSpan(_ value: Bool?) -> Bool {
        value ?? false
    }

    private static func spacesPreference(_ key: String) -> Bool? {
        guard let defaults = UserDefaults(suiteName: "com.apple.spaces") else { return nil }
        return defaults.object(forKey: key).map { _ in defaults.bool(forKey: key) }
    }

    /// Whether a snapped window differs enough from the size it had before to
    /// be worth resizing while the drag is already under way.
    static func needsSizeRestore(from snapped: CGSize, to restore: CGSize) -> Bool {
        restore.width > 0 && restore.height > 0
            && (abs(snapped.width - restore.width) > sizeTolerance
                || abs(snapped.height - restore.height) > sizeTolerance)
    }

    /// Where a window that returns to `restoreSize` goes once the pointer has
    /// pulled it out of its snapped place. The pointer keeps its relative spot
    /// along the title bar and its distance below the window's top, and the
    /// result stays on the display under the pointer. All in Quartz points.
    static func restoredFrame(snapped: CGRect,
                              restoreSize: CGSize,
                              pointerStart: CGPoint,
                              pointerNow: CGPoint,
                              screenFrame: CGRect?) -> CGRect {
        func limited(_ offset: CGFloat, to span: CGFloat) -> CGFloat {
            min(max(offset, 0), span)
        }
        let fraction = snapped.width > 0 ? limited((pointerStart.x - snapped.minX) / snapped.width, to: 1) : 0.5
        let down = limited(pointerStart.y - snapped.minY, to: restoreSize.height)
        var result = CGRect(origin: pointerNow, size: restoreSize)
        result.origin.x -= restoreSize.width * fraction
        result.origin.y -= down
        guard let screen = screenFrame else { return result }
        result.origin.y = max(result.origin.y, screen.minY)
        // Leave oversized windows under the grab point.
        guard restoreSize.width <= screen.width else { return result }
        result.origin.x = min(max(result.origin.x, screen.minX), screen.maxX - restoreSize.width)
        return result
    }

    static var isSystemTopWindowOverviewDragEnabled: Bool {
        guard #available(macOS 15.0, *) else { return true }
        guard let defaults = UserDefaults(suiteName: "com.apple.dock") else { return true }
        let key = "enterMissionControlByTopWindowDrag"
        let value = defaults.object(forKey: key).map { _ in defaults.bool(forKey: key) }
        return systemTopWindowOverviewDragEnabled(value: value)
    }

    /// The top-edge gesture also arrives enabled before its preference is
    /// written. The event tap keeps a confirmed window drag away from the
    /// physical top while edge snapping uses the menu bar's lower boundary.
    static func systemTopWindowOverviewDragEnabled(value: Bool?) -> Bool {
        value ?? true
    }

    /// Keeps a confirmed window drag one point inside the display while the
    /// pointer is pressed against its top edge. The snap target still sees the
    /// edge, but the system never receives the exact coordinate that opens its
    /// window overview. Callers must only use this after proving that a window,
    /// rather than content inside it, is moving.
    static func locationAvoidingSystemTopDrag(_ point: CGPoint,
                                              screenFrames: [CGRect],
                                              enabledZones: Set<WindowEdgeSnapZone> =
                                                  WindowEdgeSnapZone.allEnabled) -> CGPoint {
        guard let screen = screenFrames.first(where: {
            point.x >= $0.minX && point.x <= $0.maxX
                && abs(point.y - $0.minY) < 0.5
        }), enabledZones.contains(topZone(atX: point.x, in: screen)) else { return point }
        return CGPoint(x: point.x, y: screen.minY + 1)
    }

    static func startsAtResizeHandle(_ point: CGPoint,
                                     frame: CGRect) -> Bool {
        guard point.x >= frame.minX - resizeCornerDistance,
              point.x <= frame.maxX + resizeCornerDistance,
              point.y >= frame.minY - resizeCornerDistance,
              point.y <= frame.maxY + resizeCornerDistance else { return false }
        let x = min(abs(point.x - frame.minX), abs(point.x - frame.maxX))
        let y = min(abs(point.y - frame.minY), abs(point.y - frame.maxY))
        return min(x, y) <= resizeEdgeDistance || max(x, y) <= resizeCornerDistance
    }

    static func classify(initialFrame: CGRect,
                         currentFrame: CGRect,
                         pointerStart: CGPoint,
                         pointerNow: CGPoint) -> WindowEdgeDragClassification {
        let dw = abs(currentFrame.width - initialFrame.width)
        let dh = abs(currentFrame.height - initialFrame.height)
        if (dw > sizeTolerance || dh > sizeTolerance) && sharesPerpendicularEdges(initialFrame, currentFrame) {
            return .resizing
        }
        let travel = CGVector(dx: currentFrame.minX - initialFrame.minX, dy: currentFrame.minY - initialFrame.minY)
        let moved = hypot(travel.dx, travel.dy)
        guard moved > movementThreshold else { return .waiting }
        let input = CGVector(dx: pointerNow.x - pointerStart.x, dy: pointerNow.y - pointerStart.y)
        let dragged = hypot(input.dx, input.dy)
        guard dragged > movementThreshold, (0.2...1.8).contains(moved / dragged) else { return .unrelated }
        let dot = travel.dx * input.dx + travel.dy * input.dy
        return dot / (moved * dragged) >= 0.6 ? .moving : .unrelated
    }

    /// Resolves the hot zone under an AppKit-coordinate pointer. Screen frames
    /// choose the reachable edge; visible frames keep the result clear of the
    /// menu bar and Dock.
    ///
    /// A seam two displays share counts only while the pointer is slow across
    /// it, the way macOS tiling tells aiming from passing: a window dragged
    /// through at speed crosses to the next display, and one slowed down
    /// there tiles. An edge with nothing beyond it is a wall that stops the
    /// pointer, so it counts at any speed, and a window flung at it and let
    /// go at once still tiles. Speed along an edge never counts, so sliding
    /// from a half to a corner keeps the preview.
    ///
    /// An edge split into areas divides its length between the corners
    /// equally, the way the map in Settings draws it.
    static func target(at point: CGPoint,
                       screens: [WindowEdgeSnapScreen],
                       velocity: CGVector = .zero,
                       distance: CGFloat = activationDistance,
                       enabledZones: Set<WindowEdgeSnapZone> =
                           WindowEdgeSnapZone.allEnabled,
                       layout: WindowEdgeSnapLayout = .standard) -> WindowEdgeSnapTarget? {
        // Rank only screens with a usable edge. On seams prefer the screen
        // containing the pointer, retaining input order for all other ties.
        var winner: (rank: (CGFloat, Int), hit: Hit, visible: CGRect)?
        for screen in screens {
            let frame = screen.frame
            guard frame.width > 0, frame.height > 0,
                  screen.visibleFrame.width > 0, screen.visibleFrame.height > 0,
                  point.x >= frame.minX - distance, point.x <= frame.maxX + distance,
                  point.y >= frame.minY - distance, point.y <= frame.maxY + distance else { continue }
            let rank = (distanceSquared(from: point, to: frame), holds(frame, point) ? 0 : 1)
            if let winner, winner.rank <= rank { continue }
            if let hit = edgeHit(point, on: screen, screens: screens, velocity: velocity, distance: distance) {
                winner = (rank, hit, screen.visibleFrame)
            }
        }
        // A disabled zone on the winning display vetoes the entire snap.
        guard let (_, hit, visible) = winner, enabledZones.contains(hit.zone) else { return nil }
        let action = layout.action(for: hit.zone, along: hit.fraction)
        let rect = WindowLayoutGeometry.rect(
            for: action, current: visible, visibleFrame: visible,
            windowGap: WindowLayoutGaps.windowGap, screenGap: WindowLayoutGaps.screenGap,
            marginPercent: WindowLayoutMargin.percent)
        return WindowEdgeSnapTarget(zone: hit.zone, action: action, frame: rect.integral, visibleFrame: visible)
    }

    private typealias Hit = (zone: WindowEdgeSnapZone, fraction: CGFloat)

    private static func edgeHit(_ point: CGPoint, on screen: WindowEdgeSnapScreen,
                                screens: [WindowEdgeSnapScreen], velocity: CGVector,
                                distance: CGFloat) -> Hit? {
        let frame = screen.frame
        func available(_ speed: CGFloat, beyond probe: CGPoint) -> Bool {
            abs(speed) <= crossingSpeed || !screens.contains { $0.frame != frame && $0.frame.contains(probe) }
        }
        // Check horizontal edges first. The menu bar belongs to the top target.
        let top = min(max(screen.visibleFrame.maxY, frame.minY), frame.maxY)
        let x = horizontalCornerWidth(for: frame)
        func horizontal(_ leading: WindowEdgeSnapZone, _ middle: WindowEdgeSnapZone,
                        _ trailing: WindowEdgeSnapZone) -> Hit {
            if point.x <= frame.minX + x { return (leading, 0) }
            if point.x >= frame.maxX - x { return (trailing, 0) }
            return (middle, (point.x - frame.minX - x) / max(1, frame.width - x * 2))
        }
        if point.y >= top - distance,
           available(velocity.dy, beyond: CGPoint(x: point.x, y: frame.maxY + 0.5)) {
            return horizontal(.topLeft, .top, .topRight)
        }
        if abs(point.y - frame.minY) <= distance,
           available(velocity.dy, beyond: CGPoint(x: point.x, y: frame.minY - 0.5)) {
            return horizontal(.bottomLeft, .bottom, .bottomRight)
        }
        let left = abs(point.x - frame.minX) <= distance
            && available(velocity.dx, beyond: CGPoint(x: frame.minX - 0.5, y: point.y))
        if !left {
            guard abs(point.x - frame.maxX) <= distance,
                  available(velocity.dx, beyond: CGPoint(x: frame.maxX + 0.5, y: point.y)) else { return nil }
        }
        let y = min(max(frame.height * 0.18, 80), 160)
        if point.y >= frame.maxY - y { return (left ? .topLeft : .topRight, 0) }
        if point.y <= frame.minY + y { return (left ? .bottomLeft : .bottomRight, 0) }
        return (left ? .left : .right, (frame.maxY - y - point.y) / max(1, frame.height - y * 2))
    }

    private static func horizontalCornerWidth(for frame: CGRect) -> CGFloat {
        min(max(frame.width * 0.18, 96), 180)
    }

    private static func topZone(atX x: CGFloat, in frame: CGRect) -> WindowEdgeSnapZone {
        let cornerWidth = horizontalCornerWidth(for: frame)
        if x <= frame.minX + cornerWidth { return .topLeft }
        if x >= frame.maxX - cornerWidth { return .topRight }
        return .top
    }

    private static func sharesPerpendicularEdges(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let sharesVerticalEdge = abs(lhs.minX - rhs.minX) <= sizeTolerance
            || abs(lhs.maxX - rhs.maxX) <= sizeTolerance
        let sharesHorizontalEdge = abs(lhs.minY - rhs.minY) <= sizeTolerance
            || abs(lhs.maxY - rhs.maxY) <= sizeTolerance
        return sharesVerticalEdge && sharesHorizontalEdge
    }

    /// Which display an AppKit coordinate belongs to. The pointer lives in
    /// Quartz space, where each display owns its left and top rows, so a seam
    /// coordinate belongs to the display on its right or, once y is flipped,
    /// to the one below it.
    private static func holds(_ frame: CGRect, _ point: CGPoint) -> Bool {
        point.x >= frame.minX && point.x < frame.maxX
            && point.y > frame.minY && point.y <= frame.maxY
    }

    private static func distanceSquared(from point: CGPoint, to frame: CGRect) -> CGFloat {
        let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
        let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
        return dx * dx + dy * dy
    }
}

/// The pointer layout mode also accepts a held modifier chord. Ordinary global
/// shortcuts retain their key requirement and their existing storage format.
enum WindowDirectionalTrigger: Equatable {
    case key(GlobalShortcut)
    case modifiers(GlobalShortcutModifiers)

    init?(storageValue: String) {
        if storageValue.hasPrefix("modifiers:") {
            let tokens = storageValue.dropFirst("modifiers:".count).split(separator: "+", omittingEmptySubsequences: false)
            guard let modifiers = WindowGestureSupport.parseModifiers(tokens),
                  modifiers.isValidWindowDirectionalTrigger else { return nil }
            self = .modifiers(modifiers)
        } else {
            guard let shortcut = GlobalShortcut(storageValue: storageValue) else { return nil }
            self = .key(shortcut)
        }
    }

    var storageValue: String {
        switch self {
        case .key(let shortcut): return shortcut.storageValue
        case .modifiers(let modifiers): return "modifiers:" + modifiers.storageTokens.joined(separator: "+")
        }
    }

    var displayString: String {
        switch self {
        case .key(let shortcut): return shortcut.displayString
        case .modifiers(let modifiers): return modifiers.keyCaps.joined()
        }
    }
}

extension GlobalShortcutModifiers {
    /// A bare Command, Option or Control chord collides with ordinary app
    /// shortcuts and modifier-clicks. Shift may join a trigger, but it does
    /// not make a single primary modifier safe on its own.
    var isValidWindowDirectionalTrigger: Bool {
        intersection([.control, .option, .command]).rawValue.nonzeroBitCount >= 2
    }
}

/// Passive policy for the modifier chord that arms pointer layout. Modifier
/// changes and shortcut-cancelling keys are observed without holding the event
/// while the main queue looks up or places a window.
enum WindowDirectionalModifierTapSupport {
    static let options: CGEventTapOptions = .listenOnly
    static let eventMask: CGEventMask = {
        let events: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .leftMouseUp,
                                     .rightMouseDown, .rightMouseUp, .otherMouseDown,
                                     .otherMouseUp, .scrollWheel]
        return events.reduce(CGEventMask(0)) { mask, event in
            mask | (CGEventMask(1) << event.rawValue)
        }
    }()

    static func afterCallback(_ work: @escaping () -> Void) {
        DispatchQueue.main.async { work() }
    }
}

/// Native modifier-click, scroll and keyboard input always wins over a
/// modifier-only pointer layout. Kept pure so input custody stays covered
/// without manufacturing system-wide events in tests.
enum WindowDirectionalModifierInputPolicy {
    static func canBegin(mouseButtonPressed: Bool,
                         pointerInputSinceArm: Bool) -> Bool {
        !mouseButtonPressed && !pointerInputSinceArm
    }

    static func cancelsAndPassesThrough(_ type: CGEventType) -> Bool {
        switch type {
        case .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown: return true
        default: return false
        }
    }
}

/// Button history follows the same passive stream as the chord. A button
/// released before a delayed callback still counts as held at the chord's press.
struct WindowDirectionalModifierButtons {
    private(set) var mask: UInt32 = 0
    var isPressed: Bool { mask != 0 }

    static func current() -> Self {
        var state = Self()
        for index in 0..<32 {
            if let button = CGMouseButton(rawValue: UInt32(index)),
               CGEventSource.buttonState(.combinedSessionState, button: button) {
                state.mask |= UInt32(1) << index
            }
        }
        return state
    }

    mutating func observe(_ type: CGEventType, buttonNumber: Int64) {
        let index: Int64
        switch type {
        case .leftMouseDown, .leftMouseUp: index = 0
        case .rightMouseDown, .rightMouseUp: index = 1
        case .otherMouseDown, .otherMouseUp: index = buttonNumber
        default: return
        }
        guard index >= 0 && index < 32 else { return }
        let bit = UInt32(1) << index
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: mask |= bit
        default: mask &= ~bit
        }
    }
}

/// Event-source counters catch a quick click or scroll that completes while
/// the main queue is still waiting to start the deferred gesture. Reading the
/// counters also catches input that arrives during synchronous target lookup.
struct WindowDirectionalModifierPointerSnapshot: Equatable {
    let leftMouseDown: UInt32
    let rightMouseDown: UInt32
    let otherMouseDown: UInt32
    let scrollWheel: UInt32

    static func current() -> Self {
        Self(
            leftMouseDown: CGEventSource.counterForEventType(
                .combinedSessionState, eventType: .leftMouseDown),
            rightMouseDown: CGEventSource.counterForEventType(
                .combinedSessionState, eventType: .rightMouseDown),
            otherMouseDown: CGEventSource.counterForEventType(
                .combinedSessionState, eventType: .otherMouseDown),
            scrollWheel: CGEventSource.counterForEventType(
                .combinedSessionState, eventType: .scrollWheel)
        )
    }

    func hasPointerInput(since earlier: Self) -> Bool {
        self != earlier
    }
}

enum WindowDirectionalModifierStartupOutcome<Value> {
    case ready(Value)
    case cancelled
    case observationFailed
    case targetUnavailable
}

/// Orders the active observation and custody checks around target lookup. The
/// injected seams let tests introduce pointer input at either race boundary
/// without posting real system events.
enum WindowDirectionalModifierStartupGuard {
    static func resolve<Value>(
        armedAt: WindowDirectionalModifierPointerSnapshot?,
        currentSnapshot: () -> WindowDirectionalModifierPointerSnapshot,
        mouseButtonPressed: () -> Bool,
        startObserving: () -> Bool,
        isCurrent: () -> Bool = { true },
        lookupTarget: () -> Value?
    ) -> WindowDirectionalModifierStartupOutcome<Value> {
        func stillEligible() -> Bool {
            guard isCurrent() else { return false }
            let interrupted: Bool
            if let armedAt {
                interrupted = currentSnapshot().hasPointerInput(since: armedAt)
            } else {
                interrupted = false
            }
            return WindowDirectionalModifierInputPolicy.canBegin(
                mouseButtonPressed: mouseButtonPressed(), pointerInputSinceArm: interrupted)
        }

        // Each synchronous operation can admit new input. A failed operation
        // owns its error, while a successful one needs a fresh custody check.
        guard stillEligible() else { return .cancelled }
        guard startObserving() else { return .observationFailed }
        guard stillEligible() else { return .cancelled }
        switch lookupTarget() {
        case nil: return .targetUnavailable
        case .some(let target): return stillEligible() ? .ready(target) : .cancelled
        }
    }
}

/// A modifier chord starts once, finishes on its first required-key release,
/// and cannot restart until all its keys are up. Extra modifiers cancel it.
struct WindowDirectionalModifierOwnership: Equatable {
    let registrationID: UUID
    let generation: UInt64
}

struct WindowDirectionalModifierHold {
    enum Decision { case none, begin, finish, cancel }
    let expected: GlobalShortcutModifiers
    private let registrationID = UUID()
    var ownership: WindowDirectionalModifierOwnership {
        WindowDirectionalModifierOwnership(registrationID: registrationID, generation: generation)
    }
    private(set) var generation: UInt64 = 0
    private enum Phase { case listening, tracking, releasing }
    private var phase: Phase
    private var held: GlobalShortcutModifiers

    init(expected: GlobalShortcutModifiers, initiallyHeld: GlobalShortcutModifiers = []) {
        self.expected = expected
        held = initiallyHeld
        phase = initiallyHeld.isEmpty ? .listening : .releasing
    }

    mutating func cancel() {
        generation &+= 1
        phase = .releasing
    }

    mutating func cancelForKeyPress() -> Bool {
        cancelForInput()
    }

    mutating func cancelForInput() -> Bool {
        guard phase == .tracking || !held.isEmpty else { return false }
        cancel()
        return true
    }

    mutating func update(_ held: GlobalShortcutModifiers) -> Decision {
        self.held = held
        switch phase {
        case .releasing:
            if held.isEmpty { phase = .listening }
            return .none
        case .listening:
            if held == expected {
                generation &+= 1
                phase = .tracking
                return .begin
            }
            guard !held.isSubset(of: expected) else { return .none }
        case .tracking:
            guard held != expected else { return .none }
        }

        // Losing a required key ends an active gesture, even when another
        // modifier arrived in the same flags-changed event.
        let finished = phase == .tracking && !held.isSuperset(of: expected)
        cancel()
        if held.isEmpty { phase = .listening }
        return finished ? .finish : .cancel
    }
}

enum WindowDirectionalModifierCancellation {
    case cancelHold
    case preserveHold

    func applied(to hold: WindowDirectionalModifierHold) -> WindowDirectionalModifierHold {
        guard self == .cancelHold else { return hold }
        var cancelled = hold
        cancelled.cancel()
        return cancelled
    }
}

/// The persistent pointer tap watches only the events its active features use.
struct WindowLayoutPointerDemand: OptionSet {
    let rawValue: Int

    static let gesture = Self(rawValue: 1 << 0)
    static let edgeSnap = Self(rawValue: 1 << 1)

    private static let gestureMask: CGEventMask = [
        CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp,
        .rightMouseDown, .rightMouseDragged, .rightMouseUp,
    ].reduce(0) { $0 | (CGEventMask(1) << $1.rawValue) }

    private static let edgeSnapMask: CGEventMask = [
        CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged,
    ].reduce(0) { $0 | (CGEventMask(1) << $1.rawValue) }

    var eventMask: CGEventMask {
        var mask: CGEventMask = 0
        if contains(.gesture) { mask |= Self.gestureMask }
        if contains(.edgeSnap) { mask |= Self.edgeSnapMask }
        return mask
    }

    func observes(_ type: CGEventType) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            return !isEmpty
        }
        return eventMask & (CGEventMask(1) << type.rawValue) != 0
    }
}
