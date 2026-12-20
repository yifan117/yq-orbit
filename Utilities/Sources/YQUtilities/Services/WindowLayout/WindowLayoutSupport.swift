// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20 for window placement and repeat actions.

import CoreGraphics
import Darwin
import Foundation

enum WindowLayoutTargetCapability: Equatable {
    case position
    case frame
    case fullScreen
}

enum WindowLayoutShortcutConflict: Equatable {
    case directional
    case action(WindowLayoutAction)

    static func find(_ shortcut: GlobalShortcut, directional: GlobalShortcut?,
                     excluding excluded: WindowLayoutAction? = nil,
                     actionShortcut: (WindowLayoutAction) -> GlobalShortcut?) -> Self? {
        if directional == shortcut { return .directional }
        guard let action = WindowLayoutAction.shortcutActions.first(where: {
            $0 != excluded && actionShortcut($0) == shortcut
        }) else { return nil }
        return .action(action)
    }
}

enum WindowLayoutAction: String, CaseIterable, Identifiable {
    case leftHalf, rightHalf, topHalf, bottomHalf, centerHalf
    case leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds, centerTwoThirds
    case topThird, middleThird, bottomThird, topTwoThirds, bottomTwoThirds
    case topQuarter, upperMiddleQuarter, lowerMiddleQuarter, bottomQuarter
    case leftQuarter, leftMiddleQuarter, rightMiddleQuarter, rightQuarter
    case topLeftSixth, topCenterSixth, topRightSixth
    case bottomLeftSixth, bottomCenterSixth, bottomRightSixth
    case topLeft, topRight, bottomLeft, bottomRight
    case maximize, marginMaximize, fullScreen, center
    case previousDisplay, nextDisplay, restore

    var id: String { rawValue }

    static let shortcutActions: [WindowLayoutAction] = [
        .leftHalf, .rightHalf, .topHalf, .bottomHalf, .centerHalf,
        .leftThird, .centerThird, .rightThird, .leftTwoThirds, .rightTwoThirds, .centerTwoThirds,
        .topThird, .middleThird, .bottomThird, .topTwoThirds, .bottomTwoThirds,
        .topQuarter, .upperMiddleQuarter, .lowerMiddleQuarter, .bottomQuarter,
        .leftQuarter, .leftMiddleQuarter, .rightMiddleQuarter, .rightQuarter,
        .topLeftSixth, .topCenterSixth, .topRightSixth,
        .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth,
        .topLeft, .topRight, .bottomLeft, .bottomRight,
        .maximize, .marginMaximize, .fullScreen, .center, .restore,
        .previousDisplay, .nextDisplay,
    ]

    var supportsShortcut: Bool {
        Self.shortcutActions.contains(self)
    }

    var targetCapability: WindowLayoutTargetCapability {
        switch self {
        case .center, .restore:
            return .position
        case .fullScreen:
            return .fullScreen
        default:
            return .frame
        }
    }

    var shortcutID: UInt32 {
        switch self {
        case .leftHalf: return 30
        case .rightHalf: return 31
        case .topHalf: return 32
        case .bottomHalf: return 33
        case .topLeft: return 34
        case .topRight: return 35
        case .bottomLeft: return 36
        case .bottomRight: return 37
        case .maximize: return 38
        case .center: return 39
        case .restore: return 40
        case .leftThird: return 41
        case .centerThird: return 42
        case .rightThird: return 43
        case .leftTwoThirds: return 44
        case .rightTwoThirds: return 45
        case .nextDisplay: return 46
        case .topLeftSixth: return 47
        case .topCenterSixth: return 48
        case .topRightSixth: return 49
        case .bottomLeftSixth: return 50
        case .bottomCenterSixth: return 51
        case .bottomRightSixth: return 52
        case .fullScreen: return 53
        case .previousDisplay: return 54
        case .marginMaximize: return 55
        case .centerTwoThirds: return 56
        case .centerHalf: return 57
        case .upperMiddleQuarter: return 58
        case .lowerMiddleQuarter: return 59
        case .bottomQuarter: return 60
        case .topThird: return 61
        case .middleThird: return 62
        case .bottomThird: return 63
        case .topTwoThirds: return 64
        case .bottomTwoThirds: return 65
        // 56 went to center two thirds upstream, so the top quarter takes the
        // next free id rather than moving an already-registered shortcut.
        case .topQuarter: return 66
        case .leftQuarter: return 67
        case .leftMiddleQuarter: return 68
        case .rightMiddleQuarter: return 69
        case .rightQuarter: return 70
        }
    }

    init?(shortcutID: UInt32) {
        guard let action = Self.allCases.first(where: { $0.shortcutID == shortcutID }) else { return nil }
        self = action
    }

    var shortcutKey: String {
        switch self {
        case .leftHalf: return DefaultsKey.windowLayoutShortcutLeft
        case .rightHalf: return DefaultsKey.windowLayoutShortcutRight
        case .topHalf: return DefaultsKey.windowLayoutShortcutTop
        case .bottomHalf: return DefaultsKey.windowLayoutShortcutBottom
        case .centerHalf: return DefaultsKey.windowLayoutShortcutCenterHalf
        case .topLeft: return DefaultsKey.windowLayoutShortcutTopLeft
        case .topRight: return DefaultsKey.windowLayoutShortcutTopRight
        case .bottomLeft: return DefaultsKey.windowLayoutShortcutBottomLeft
        case .bottomRight: return DefaultsKey.windowLayoutShortcutBottomRight
        case .maximize: return DefaultsKey.windowLayoutShortcutMaximize
        case .marginMaximize: return DefaultsKey.windowLayoutShortcutMarginMaximize
        case .fullScreen: return DefaultsKey.windowLayoutShortcutFullScreen
        case .center: return DefaultsKey.windowLayoutShortcutCenter
        case .restore: return DefaultsKey.windowLayoutShortcutRestore
        case .leftThird: return DefaultsKey.windowLayoutShortcutLeftThird
        case .centerThird: return DefaultsKey.windowLayoutShortcutCenterThird
        case .rightThird: return DefaultsKey.windowLayoutShortcutRightThird
        case .leftTwoThirds: return DefaultsKey.windowLayoutShortcutLeftTwoThirds
        case .rightTwoThirds: return DefaultsKey.windowLayoutShortcutRightTwoThirds
        case .centerTwoThirds: return DefaultsKey.windowLayoutShortcutCenterTwoThirds
        case .topThird: return DefaultsKey.windowLayoutShortcutTopThird
        case .middleThird: return DefaultsKey.windowLayoutShortcutMiddleThird
        case .bottomThird: return DefaultsKey.windowLayoutShortcutBottomThird
        case .topTwoThirds: return DefaultsKey.windowLayoutShortcutTopTwoThirds
        case .bottomTwoThirds: return DefaultsKey.windowLayoutShortcutBottomTwoThirds
        case .topQuarter: return DefaultsKey.windowLayoutShortcutTopQuarter
        case .upperMiddleQuarter: return DefaultsKey.windowLayoutShortcutUpperMiddleQuarter
        case .lowerMiddleQuarter: return DefaultsKey.windowLayoutShortcutLowerMiddleQuarter
        case .bottomQuarter: return DefaultsKey.windowLayoutShortcutBottomQuarter
        case .leftQuarter: return DefaultsKey.windowLayoutShortcutLeftQuarter
        case .leftMiddleQuarter: return DefaultsKey.windowLayoutShortcutLeftMiddleQuarter
        case .rightMiddleQuarter: return DefaultsKey.windowLayoutShortcutRightMiddleQuarter
        case .rightQuarter: return DefaultsKey.windowLayoutShortcutRightQuarter
        case .previousDisplay: return DefaultsKey.windowLayoutShortcutPreviousDisplay
        case .nextDisplay: return DefaultsKey.windowLayoutShortcutNextDisplay
        case .topLeftSixth: return DefaultsKey.windowLayoutShortcutTopLeftSixth
        case .topCenterSixth: return DefaultsKey.windowLayoutShortcutTopCenterSixth
        case .topRightSixth: return DefaultsKey.windowLayoutShortcutTopRightSixth
        case .bottomLeftSixth: return DefaultsKey.windowLayoutShortcutBottomLeftSixth
        case .bottomCenterSixth: return DefaultsKey.windowLayoutShortcutBottomCenterSixth
        case .bottomRightSixth: return DefaultsKey.windowLayoutShortcutBottomRightSixth
        }
    }

    /// Existing actions keep their established shortcuts. New actions start
    /// unassigned so enabling Window Layout never claims extra system-wide
    /// combinations without an explicit choice.
    var defaultShortcut: GlobalShortcut? {
        switch self {
        case .leftHalf: return .windowLayoutLeftDefault
        case .rightHalf: return .windowLayoutRightDefault
        case .topHalf: return .windowLayoutTopDefault
        case .bottomHalf: return .windowLayoutBottomDefault
        case .topLeft: return .windowLayoutTopLeftDefault
        case .topRight: return .windowLayoutTopRightDefault
        case .bottomLeft: return .windowLayoutBottomLeftDefault
        case .bottomRight: return .windowLayoutBottomRightDefault
        case .maximize: return .windowLayoutMaximizeDefault
        case .center: return .windowLayoutCenterDefault
        case .restore: return .windowLayoutRestoreDefault
        case .leftThird: return .windowLayoutLeftThirdDefault
        case .centerThird: return .windowLayoutCenterThirdDefault
        case .rightThird: return .windowLayoutRightThirdDefault
        case .leftTwoThirds: return .windowLayoutLeftTwoThirdsDefault
        case .rightTwoThirds: return .windowLayoutRightTwoThirdsDefault
        case .nextDisplay: return .windowLayoutNextDisplayDefault
        case .topLeftSixth, .topCenterSixth, .topRightSixth,
                .bottomLeftSixth, .bottomCenterSixth, .bottomRightSixth,
                .topThird, .middleThird, .bottomThird, .topTwoThirds, .bottomTwoThirds,
                .topQuarter, .upperMiddleQuarter, .lowerMiddleQuarter, .bottomQuarter,
                .leftQuarter, .leftMiddleQuarter, .rightMiddleQuarter, .rightQuarter,
                .marginMaximize, .fullScreen, .previousDisplay, .centerHalf, .centerTwoThirds:
            // New actions must never claim a system-wide combination unasked.
            return nil
        }
    }

    /// Stored value meaning the user removed this action's shortcut (issue
    /// #169): most people use a handful of layouts, and every registered
    /// hotkey occupies a system-wide key combo other apps then cannot use.
    static let clearedShortcutStorageValue = "none"

    /// Resolves a stored shortcut value: the saved shortcut, the default when
    /// nothing was saved or the value is corrupt, or nil when the user
    /// explicitly cleared it.
    static func resolvedShortcut(storedValue: String?,
                                 defaultShortcut: GlobalShortcut?) -> GlobalShortcut? {
        guard let storedValue else { return defaultShortcut }
        if storedValue == clearedShortcutStorageValue { return nil }
        return GlobalShortcut(storageValue: storedValue) ?? defaultShortcut
    }

    /// The action's effective shortcut; nil when the user removed it.
    var savedShortcut: GlobalShortcut? {
        Self.resolvedShortcut(storedValue: UserDefaults.standard.string(forKey: shortcutKey),
                              defaultShortcut: defaultShortcut)
    }

    /// Which actions the user hid from the layout grid, parsed from the
    /// stored comma-separated list. Unknown names are dropped, so a value
    /// written by a newer version never corrupts the set. Hiding only
    /// declutters the grid; an assigned shortcut keeps working.
    static func hiddenActions(from storedValue: String) -> Set<WindowLayoutAction> {
        Set(storedValue.split(separator: ",")
            .compactMap { WindowLayoutAction(rawValue: $0.trimmingCharacters(in: .whitespaces)) })
    }

    /// The storage value for a hidden set: sorted so equal sets always
    /// serialize identically.
    static func hiddenActionsStorageValue(_ actions: Set<WindowLayoutAction>) -> String {
        actions.map(\.rawValue).sorted().joined(separator: ",")
    }

    func title(_ text: WindowLayoutFeatureStrings) -> String {
        switch self {
        case .leftHalf: return text.leftHalf
        case .rightHalf: return text.rightHalf
        case .topHalf: return text.topHalf
        case .bottomHalf: return text.bottomHalf
        case .centerHalf: return text.centerHalf
        case .topLeft: return text.topLeft
        case .topRight: return text.topRight
        case .bottomLeft: return text.bottomLeft
        case .bottomRight: return text.bottomRight
        case .maximize: return text.maximize
        case .marginMaximize: return text.marginMaximize
        case .fullScreen: return text.fullScreen
        case .center: return text.center
        case .restore: return text.restore
        case .leftThird: return text.leftThird
        case .centerThird: return text.centerThird
        case .rightThird: return text.rightThird
        case .leftTwoThirds: return text.leftTwoThirds
        case .rightTwoThirds: return text.rightTwoThirds
        case .centerTwoThirds: return text.centerTwoThirds
        case .topThird: return text.topThird
        case .middleThird: return text.middleThird
        case .bottomThird: return text.bottomThird
        case .topTwoThirds: return text.topTwoThirds
        case .bottomTwoThirds: return text.bottomTwoThirds
        case .topQuarter: return text.topQuarter
        case .upperMiddleQuarter: return text.upperMiddleQuarter
        case .lowerMiddleQuarter: return text.lowerMiddleQuarter
        case .bottomQuarter: return text.bottomQuarter
        case .leftQuarter: return text.leftQuarter
        case .leftMiddleQuarter: return text.leftMiddleQuarter
        case .rightMiddleQuarter: return text.rightMiddleQuarter
        case .rightQuarter: return text.rightQuarter
        case .topLeftSixth: return text.topLeftSixth
        case .topCenterSixth: return text.topCenterSixth
        case .topRightSixth: return text.topRightSixth
        case .bottomLeftSixth: return text.bottomLeftSixth
        case .bottomCenterSixth: return text.bottomCenterSixth
        case .bottomRightSixth: return text.bottomRightSixth
        case .previousDisplay: return text.previousDisplay
        case .nextDisplay: return text.nextDisplay
        }
    }

    /// Shared by every place that presents an individual placement action.
    var symbolName: String {
        switch self {
        case .leftHalf: return "rectangle.lefthalf.inset.filled"
        case .rightHalf: return "rectangle.righthalf.inset.filled"
        case .leftThird: return "rectangle.leftthird.inset.filled"
        case .rightThird: return "rectangle.rightthird.inset.filled"
        case .topHalf: return "rectangle.tophalf.filled"
        case .bottomHalf: return "rectangle.bottomhalf.filled"
        case .centerHalf, .centerThird: return "rectangle.center.inset.filled"
        case .leftTwoThirds: return "rectangle.leadinghalf.filled"
        case .rightTwoThirds: return "rectangle.trailinghalf.filled"
        case .leftQuarter: return "rectangle.portrait.leftthird.inset.filled"
        case .leftMiddleQuarter: return "rectangle.portrait.lefthalf.inset.filled"
        case .rightMiddleQuarter: return "rectangle.portrait.righthalf.inset.filled"
        case .rightQuarter: return "rectangle.portrait.rightthird.inset.filled"
        case .centerTwoThirds: return "rectangle.center.inset.filled"
        case .topThird: return "rectangle.portrait.topthird.inset.filled"
        case .middleThird: return "rectangle.portrait.center.inset.filled"
        case .bottomThird: return "rectangle.portrait.bottomthird.inset.filled"
        case .topTwoThirds: return "rectangle.portrait.tophalf.inset.filled"
        case .bottomTwoThirds: return "rectangle.portrait.bottomhalf.inset.filled"
        case .topQuarter: return "rectangle.topthird.inset.filled"
        case .upperMiddleQuarter: return "rectangle.tophalf.inset.filled"
        case .lowerMiddleQuarter: return "rectangle.bottomhalf.inset.filled"
        case .bottomQuarter: return "rectangle.bottomthird.inset.filled"
        case .topLeftSixth, .topLeft: return "arrow.up.left"
        case .topCenterSixth: return "arrow.up"
        case .topRightSixth, .topRight: return "arrow.up.right"
        case .bottomLeftSixth, .bottomLeft: return "arrow.down.left"
        case .bottomCenterSixth: return "arrow.down"
        case .bottomRightSixth, .bottomRight: return "arrow.down.right"
        case .maximize: return "arrow.up.left.and.arrow.down.right"
        case .marginMaximize: return "rectangle.inset.filled"
        case .fullScreen: return "rectangle.fill"
        case .center: return "scope"
        case .previousDisplay: return "arrow.left.to.line"
        case .nextDisplay: return "arrow.right.to.line"
        case .restore: return "arrow.uturn.backward"
        }
    }
}

/// The configurable spacing around snapped windows (issue #1068). Values are
/// in pixels, offering standard spacing presets (0 to 128 px).
enum WindowLayoutGaps {
    static let presets: [Int] = [0, 8, 16, 32, 64, 128]

    static var windowGap: CGFloat {
        CGFloat(UserDefaults.standard.integer(forKey: DefaultsKey.windowLayoutWindowGap))
    }

    static var screenGap: CGFloat {
        CGFloat(UserDefaults.standard.integer(forKey: DefaultsKey.windowLayoutScreenGap))
    }
}

enum WindowLayoutMargin {
    static let defaultPercent = 5.0
    static let percentRange = 0.0...25.0

    static var percent: Double {
        sanitizedPercent(UserDefaults.standard.object(forKey: DefaultsKey.windowLayoutMarginPercent) as? Double
            ?? defaultPercent)
    }

    static func sanitizedPercent(_ value: Double) -> Double {
        guard value.isFinite else { return defaultPercent }
        return min(max(value, percentRange.lowerBound), percentRange.upperBound)
    }

    fileprivate static func inset(_ screen: CGRect, percent: Double) -> CGRect {
        let ratio = CGFloat(sanitizedPercent(percent) / 100)
        return screen.insetBy(dx: ratio * screen.width, dy: ratio * screen.height)
    }
}

/// Whether a repeated Left or Right cycles the window through half, two thirds
/// and one third of the same display instead of
/// pushing it onto the display beside it.
enum WindowLayoutSideRepeat {
    static var cyclesThirds: Bool {
        UserDefaults.standard.bool(forKey: DefaultsKey.windowLayoutSideRepeatCyclesThirds)
    }
}

enum WindowLayoutGeometry {
    enum DisplayDirection {
        case left, right, up, down
    }

    /// Points the settle path allows a window to miss its target by. Display
    /// transfer uses the same value to treat a window as filling the source
    /// or flush with an edge, so tuning settle cannot split those checks.
    static let frameTolerance: CGFloat = 8

    // The last placement determines the repeat. Apps can constrain the size
    // enough that two distinct steps have identical frames.
    static func effectiveAction(for action: WindowLayoutAction,
                                current _: CGRect,
                                visibleFrame _: CGRect,
                                previousAction: WindowLayoutAction? = nil,
                                sideRepeatCyclesThirds: Bool = false) -> WindowLayoutAction {
        switch action {
        case .topHalf where previousAction == .topHalf:
            return .maximize
        case .leftHalf, .rightHalf:
            guard sideRepeatCyclesThirds else { return action }
            return sideCycleAction(for: action, previousAction: previousAction) ?? action
        default:
            return action
        }
    }

    static func sideCycleAction(for action: WindowLayoutAction,
                                previousAction: WindowLayoutAction?) -> WindowLayoutAction? {
        switch (action, previousAction) {
        case (.leftHalf, .leftHalf): .leftTwoThirds
        case (.leftHalf, .leftTwoThirds): .leftThird
        case (.leftHalf, .leftThird): .leftHalf
        case (.rightHalf, .rightHalf): .rightTwoThirds
        case (.rightHalf, .rightTwoThirds): .rightThird
        case (.rightHalf, .rightThird): .rightHalf
        default: nil
        }
    }

    // Remember the key separately from its result. A direct thirds shortcut
    // should start a fresh sequence on the next half press.
    static func sideCyclePress(for action: WindowLayoutAction,
                               cyclesThirds: Bool) -> WindowLayoutAction? {
        guard cyclesThirds else { return nil }
        switch action {
        case .leftHalf, .rightHalf: return action
        default: return nil
        }
    }

    static func sideCycleResumes(pressing action: WindowLayoutAction,
                                 settled: WindowLayoutSettledFrame?) -> Bool {
        settled?.pressedAction == action
    }

    static func sideCycleContinues(current: WindowLayoutFrame,
                                   settled: WindowLayoutSettledFrame?,
                                   tolerance: CGFloat) -> Bool {
        guard let settled else { return false }
        // A delayed resize can leave either the observed or requested frame.
        return [settled.actual, settled.requested].contains {
            current.isClose(to: $0, tolerance: tolerance)
        }
    }

    static func settledFrameRefreshAccepts(actual: WindowLayoutFrame,
                                           settled: WindowLayoutSettledFrame,
                                           tolerance: CGFloat) -> Bool {
        if actual.isClose(to: settled.requested, tolerance: tolerance) { return true }
        // Check each component independently. Getting the width right cannot
        // compensate for a manual drag away from the requested origin.
        let components: [KeyPath<WindowLayoutFrame, CGFloat>] = [
            \.origin.x, \.origin.y, \.size.width, \.size.height,
        ]
        return components.allSatisfy { component in
            let goal = settled.requested[keyPath: component]
            let priorError = abs(settled.actual[keyPath: component] - goal)
            return abs(actual[keyPath: component] - goal) <= priorError + tolerance
        }
    }

    static func displayCrossing(
        for action: WindowLayoutAction,
        previousAction: WindowLayoutAction?,
        sideRepeatCyclesThirds: Bool = false
    ) -> (action: WindowLayoutAction, direction: DisplayDirection)? {
        guard previousAction == action,
              sideCyclePress(for: action, cyclesThirds: sideRepeatCyclesThirds) == nil else { return nil }
        return switch action {
        case .topHalf: (.bottomHalf, .up)
        case .bottomHalf: (.topHalf, .down)
        case .leftHalf: (.rightHalf, .left)
        case .rightHalf: (.leftHalf, .right)
        default: nil
        }
    }

    static func neighbourIndex(currentIndex: Int,
                               frames: [CGRect],
                               direction: DisplayDirection) -> Int? {
        guard frames.indices.contains(currentIndex) else { return nil }
        let current = frames[currentIndex]
        // Sort facing edges in travel order, then by perpendicular distance.
        // Sideways moves compare origins even when the displays overlap.
        var best: (edge: CGFloat, offset: CGFloat, index: Int)?
        for (index, frame) in frames.enumerated() {
            let edge: CGFloat
            let offset: CGFloat
            switch direction {
            case .left, .right:
                let sign: CGFloat = direction == .left ? -1 : 1
                edge = sign * frame.minX
                guard edge > sign * current.minX else { continue }
                offset = abs(frame.midY - current.midY)
            case .up:
                guard frame.minY >= current.maxY else { continue }
                edge = frame.minY
                offset = abs(frame.midX - current.midX)
            case .down:
                guard frame.maxY <= current.minY else { continue }
                edge = -frame.maxY
                offset = abs(frame.midX - current.midX)
            }
            let candidate = (edge, offset, index)
            if let best, best <= candidate { continue }
            best = candidate
        }
        return best?.index
    }

    // One definition per action drives initial placement, recovery from an
    // app's size constraints and the final acceptance check. AppKit's lower
    // Y coordinates are at the bottom of the display.
    private enum Layout {
        case tile(Slice, Slice)
        case maximize, margin, center, transfer, system

        init(_ action: WindowLayoutAction) {
            self = switch action {
            case .leftHalf: .tile(.firstHalf, .full)
            case .rightHalf: .tile(.lastHalf, .full)
            case .centerHalf: .tile(.middleHalf, .full)
            case .bottomHalf: .tile(.full, .firstHalf)
            case .topHalf: .tile(.full, .lastHalf)

            case .leftThird: .tile(.firstThird, .full)
            case .centerThird: .tile(.middleThird, .full)
            case .rightThird: .tile(.lastThird, .full)
            case .leftTwoThirds: .tile(.firstTwoThirds, .full)
            case .centerTwoThirds: .tile(.middleTwoThirds, .full)
            case .rightTwoThirds: .tile(.lastTwoThirds, .full)
            case .bottomThird: .tile(.full, .firstThird)
            case .middleThird: .tile(.full, .middleThird)
            case .topThird: .tile(.full, .lastThird)
            case .bottomTwoThirds: .tile(.full, .firstTwoThirds)
            case .topTwoThirds: .tile(.full, .lastTwoThirds)

            case .leftQuarter: .tile(.firstQuarter, .full)
            case .leftMiddleQuarter: .tile(.secondQuarter, .full)
            case .rightMiddleQuarter: .tile(.thirdQuarter, .full)
            case .rightQuarter: .tile(.lastQuarter, .full)
            case .bottomQuarter: .tile(.full, .firstQuarter)
            case .lowerMiddleQuarter: .tile(.full, .secondQuarter)
            case .upperMiddleQuarter: .tile(.full, .thirdQuarter)
            case .topQuarter: .tile(.full, .lastQuarter)

            case .bottomLeft: .tile(.firstHalf, .firstHalf)
            case .bottomRight: .tile(.lastHalf, .firstHalf)
            case .topLeft: .tile(.firstHalf, .lastHalf)
            case .topRight: .tile(.lastHalf, .lastHalf)
            case .bottomLeftSixth: .tile(.firstThird, .firstHalf)
            case .bottomCenterSixth: .tile(.middleThird, .firstHalf)
            case .bottomRightSixth: .tile(.lastThird, .firstHalf)
            case .topLeftSixth: .tile(.firstThird, .lastHalf)
            case .topCenterSixth: .tile(.middleThird, .lastHalf)
            case .topRightSixth: .tile(.lastThird, .lastHalf)

            case .maximize: .maximize
            case .marginMaximize: .margin
            case .center: .center
            case .previousDisplay, .nextDisplay: .transfer
            case .restore, .fullScreen: .system
            }
        }
    }

    private enum Slice {
        case full
        case firstHalf, middleHalf, lastHalf
        case firstThird, middleThird, lastThird
        case firstTwoThirds, middleTwoThirds, lastTwoThirds
        case firstQuarter, secondQuarter, thirdQuarter, lastQuarter

        var anchor: Anchor {
            switch self {
            case .full: .fill
            case .firstHalf, .firstThird, .firstTwoThirds, .firstQuarter, .secondQuarter: .low
            case .middleHalf, .middleThird, .middleTwoThirds: .middle
            case .lastHalf, .lastThird, .lastTwoThirds, .thirdQuarter, .lastQuarter: .high
            }
        }

        func resolve(in axis: Span) -> Span {
            let length: CGFloat
            switch self {
            case .full: return axis
            case .firstHalf, .middleHalf, .lastHalf: length = axis.length / 2
            case .firstThird, .middleThird, .lastThird: length = axis.length / 3
            case .firstTwoThirds, .middleTwoThirds, .lastTwoThirds: length = axis.length / 3 * 2
            case .firstQuarter, .secondQuarter, .thirdQuarter, .lastQuarter: length = axis.length / 4
            }
            // Preserve the order of operations at fractional grid lines.
            let start: CGFloat = switch self {
            case .lastHalf: axis.mid
            case .secondQuarter, .middleThird: axis.start + length
            case .thirdQuarter: axis.start + length * 2
            default: anchor.origin(in: axis, length: length)
            }
            return Span(start: start, length: length)
        }
    }

    private enum Anchor {
        case low, middle, high, fill

        func origin(in target: Span, length: CGFloat) -> CGFloat {
            switch self {
            case .low, .fill: target.start
            case .middle: target.mid - length / 2
            case .high: target.end - length
            }
        }

        func matches(_ actual: Span, target: Span, tolerance: CGFloat) -> Bool {
            let low = abs(actual.start - target.start) <= tolerance
            let high = abs(actual.end - target.end) <= tolerance
            return switch self {
            case .low: low
            case .high: high
            case .middle: abs(actual.mid - target.mid) <= tolerance
            case .fill: actual.length >= target.length * 0.82 || (low && high)
            }
        }
    }

    private struct Span {
        let start: CGFloat
        let length: CGFloat
        var mid: CGFloat { start + length / 2 }
        var end: CGFloat { start + length }

        static func x(_ rect: CGRect) -> Span { Span(start: rect.minX, length: rect.width) }
        static func y(_ rect: CGRect) -> Span { Span(start: rect.minY, length: rect.height) }

        func fitted(in bounds: Span) -> Span {
            guard length <= bounds.length else { return Span(start: bounds.start, length: length) }
            let origin = min(max(start, bounds.start), bounds.end - length)
            return Span(start: origin, length: length)
        }

        func spaced(in bounds: Span, gap: CGFloat) -> Span {
            // An integral tile can miss an outside edge by up to one point.
            let near = start - bounds.start > 1 ? gap / 2 : 0
            let far = bounds.end - end > 1 ? gap / 2 : 0
            // Even an oversized gap must leave the final point inside the tile.
            let inset = min(near, max(0, length - 1))
            return Span(start: start + inset, length: max(1, length - inset - far))
        }

        func transferred(from source: Span, to destination: Span, preferHigh: Bool) -> Span {
            // Keep left and top offsets unless the opposite edge is flush.
            // With almost no slack, a small jitter must not switch edges.
            let low = start - source.start
            let high = source.end - end
            let slack = (source.end - source.start) - (end - start)
            let opposite = preferHigh ? low : high
            let preferred = preferHigh ? high : low
            let useOpposite = slack > frameTolerance && opposite <= frameTolerance && opposite < preferred
            let size = min(destination.length, max(1, length))
            let useHigh = useOpposite ? !preferHigh : preferHigh
            let origin = useHigh ? destination.end - high - size : destination.start + low
            return Span(start: origin, length: size).fitted(in: destination)
        }
    }

    private static func integralRect(x: Span, y: Span) -> CGRect {
        CGRect(x: x.start, y: y.start, width: x.length, height: y.length).integral
    }

    static func rect(for action: WindowLayoutAction,
                     current: CGRect,
                     visibleFrame: CGRect,
                     windowGap: CGFloat = 0,
                     screenGap: CGFloat = 0,
                     marginPercent: Double = WindowLayoutMargin.defaultPercent) -> CGRect {
        switch Layout(action) {
        case let .tile(column, row):
            let screen = screenGapFrame(visibleFrame, screenGap: screenGap)
            let x = Span.x(screen)
            let y = Span.y(screen)
            // Round the tile before sharing a gap, then round the result.
            let tile = integralRect(x: column.resolve(in: x), y: row.resolve(in: y))
            guard windowGap > 0 else { return tile }
            return integralRect(x: Span.x(tile).spaced(in: x, gap: windowGap),
                                y: Span.y(tile).spaced(in: y, gap: windowGap))
        case .maximize:
            return screenGapFrame(visibleFrame, screenGap: screenGap).integral
        case .margin:
            return WindowLayoutMargin.inset(visibleFrame, percent: marginPercent).integral
        case .center:
            func centered(_ screen: Span, _ requested: CGFloat) -> Span {
                let length = min(requested, screen.length)
                return Span(start: screen.mid - length / 2, length: length)
            }
            return integralRect(x: centered(.x(visibleFrame), current.width),
                                y: centered(.y(visibleFrame), current.height))
        case .transfer, .system:
            return current.integral
        }
    }

    static func screenGapFrame(_ visibleFrame: CGRect, screenGap: CGFloat) -> CGRect {
        guard screenGap > 0 else { return visibleFrame }
        func inset(_ length: CGFloat) -> CGFloat {
            // Keep 80 points available on each axis wherever possible.
            length > 80 ? min((length - 80) / 2, screenGap) : 0
        }
        return visibleFrame.insetBy(dx: inset(visibleFrame.width), dy: inset(visibleFrame.height))
    }

    static func anchoredRect(for action: WindowLayoutAction,
                             targetRect: CGRect,
                             actualSize: CGSize,
                             visibleFrame: CGRect) -> CGRect {
        let anchors: (x: Anchor, y: Anchor)
        switch Layout(action) {
        case let .tile(column, row): anchors = (column.anchor, row.anchor)
        case .margin, .center: anchors = (.middle, .middle)
        case .transfer, .system, .maximize: return targetRect.integral
        }

        func place(_ anchor: Anchor, _ target: Span, _ measured: CGFloat, _ bounds: Span) -> Span {
            let length = max(1, measured)
            return Span(start: anchor.origin(in: target, length: length), length: length).fitted(in: bounds)
        }
        return integralRect(x: place(anchors.x, .x(targetRect), actualSize.width, .x(visibleFrame)),
                            y: place(anchors.y, .y(targetRect), actualSize.height, .y(visibleFrame)))
    }

    static func accepts(actualRect: CGRect,
                        targetRect: CGRect,
                        action: WindowLayoutAction,
                        anchorTolerance: CGFloat) -> Bool {
        guard actualRect.width > 80, actualRect.height > 80 else { return false }
        func matches(_ x: Anchor, _ y: Anchor) -> Bool {
            x.matches(.x(actualRect), target: .x(targetRect), tolerance: anchorTolerance)
                && y.matches(.y(actualRect), target: .y(targetRect), tolerance: anchorTolerance)
        }
        func coverage() -> CGFloat {
            let common = targetRect.intersection(actualRect)
            guard !common.isEmpty, !common.isNull else { return 0 }
            return common.width * common.height / max(1, targetRect.width * targetRect.height)
        }

        switch Layout(action) {
        case let .tile(column, row):
            let strip = column == .full || row == .full
            return matches(column.anchor, row.anchor) && coverage() > (strip ? 0.45 : 0.35)
        case .center: return matches(.middle, .middle)
        case .margin: return matches(.middle, .middle) && coverage() > 0.82
        case .maximize: return coverage() > 0.90
        case .transfer: return coverage() > 0.72
        case .system: return false
        }
    }

    static func rectForDisplay(current: CGRect,
                               sourceVisibleFrame: CGRect,
                               destinationVisibleFrame: CGRect) -> CGRect {
        let source = sourceVisibleFrame
        let destination = destinationVisibleFrame
        guard source.width > 0, source.height > 0,
              destination.width > 0, destination.height > 0 else { return current.integral }

        // A maximized window fills both axes even on a larger display.
        if current.width >= source.width - frameTolerance && current.height >= source.height - frameTolerance {
            return destination.integral
        }
        return integralRect(
            x: Span.x(current).transferred(from: .x(source), to: .x(destination), preferHigh: false),
            y: Span.y(current).transferred(from: .y(source), to: .y(destination), preferHigh: true)
        )
    }

    static func adjacentDisplayIndex(currentIndex: Int,
                                     frames: [CGRect],
                                     movingForward: Bool) -> Int? {
        guard frames.count >= 2, frames.indices.contains(currentIndex) else { return nil }
        func order(_ index: Int) -> (CGFloat, CGFloat, CGFloat, CGFloat, Int) {
            let frame = frames[index]
            return (frame.minX, frame.minY, frame.width, frame.height, index)
        }
        let ring = frames.indices.sorted { order($0) < order($1) }
        guard let here = ring.firstIndex(of: currentIndex) else { return nil }
        let step = movingForward ? 1 : -1
        return ring[(here + step + ring.count) % ring.count]
    }
}

struct WindowLayoutFrame: Equatable {
    var origin: CGPoint
    var size: CGSize

    func isClose(to other: WindowLayoutFrame, tolerance: CGFloat) -> Bool {
        abs(origin.x - other.origin.x) <= tolerance
            && abs(origin.y - other.origin.y) <= tolerance
            && abs(size.width - other.size.width) <= tolerance
            && abs(size.height - other.size.height) <= tolerance
    }
}

/// What a placement left behind: the frame it asked for, the one the
/// window was read back at once the placement was accepted, and the side
/// key that was pressed for it, so the size cycle follows the last key rather
/// than the last placement.
struct WindowLayoutSettledFrame: Equatable {
    var requested: WindowLayoutFrame
    var actual: WindowLayoutFrame
    var pressedAction: WindowLayoutAction? = nil
}

/// Process start time in seconds since 1970, used to prune closed processes.
/// It comes from the kernel directly: asking `NSRunningApplication`
/// for the launch date goes through LaunchServices, whose synchronous round
/// trip can hold the main thread for seconds once its per-process cache is
/// stale (measured 1.5 s for one call). A split-second layout action must never
/// wait on that.
func WindowLayoutProcessStartTime(of pid: pid_t) -> TimeInterval? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
}

struct WindowLayoutWindowKey: Hashable {
    let processID: pid_t
    /// Used when pruning by window-server metadata. A failed kernel lookup
    /// must not change how the same live window finds its history.
    let processLaunchTime: TimeInterval?
    let windowID: CGWindowID
    let application: NSObject
    let element: CFTypeRef

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.processID == rhs.processID && lhs.windowID == rhs.windowID
            && lhs.application.isEqual(rhs.application) && CFEqual(lhs.element, rhs.element)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(processID)
        hasher.combine(windowID)
    }
}

/// The window server supplies numeric IDs without asking every application
/// for AX windows. Only the current target also has a confirmed AX identity.
struct WindowLayoutActiveWindows {
    private struct WindowIdentifier: Hashable {
        let processID: pid_t
        let windowID: CGWindowID
    }

    private var visibleWindows = Set<WindowIdentifier>()
    private var processStarts: [pid_t: TimeInterval] = [:]
    private var current: WindowLayoutWindowKey?

    var isEmpty: Bool { visibleWindows.isEmpty }

    mutating func insert(processID: pid_t, windowID: CGWindowID,
                         processLaunchTime: TimeInterval?) {
        visibleWindows.insert(WindowIdentifier(processID: processID, windowID: windowID))
        if let processLaunchTime { processStarts[processID] = processLaunchTime }
    }

    mutating func insert(_ key: WindowLayoutWindowKey) {
        current = key
        insert(processID: key.processID, windowID: key.windowID, processLaunchTime: key.processLaunchTime)
    }

    func contains(_ key: WindowLayoutWindowKey) -> Bool {
        if let saved = key.processLaunchTime, let observed = processStarts[key.processID],
           saved != observed { return false }
        if let current, current.processID == key.processID && current.windowID == key.windowID {
            return current == key
        }
        return visibleWindows.contains(WindowIdentifier(processID: key.processID, windowID: key.windowID))
    }
}

/// Recent placements for each window. It stays in memory for this app session
/// and is bounded so repeated layout shortcuts cannot grow it indefinitely.
struct WindowLayoutHistory {
    static let perWindowLimit = 20

    private var framesByWindow: [WindowLayoutWindowKey: [WindowLayoutFrame]] = [:]

    var isEmpty: Bool { framesByWindow.isEmpty }

    mutating func record(_ frame: WindowLayoutFrame, for window: WindowLayoutWindowKey) {
        var frames = framesByWindow[window] ?? []
        frames.append(frame)
        if frames.count > Self.perWindowLimit {
            frames.removeFirst(frames.count - Self.perWindowLimit)
        }
        framesByWindow[window] = frames
    }

    mutating func popPrevious(for window: WindowLayoutWindowKey,
                              current: WindowLayoutFrame) -> WindowLayoutFrame? {
        guard var frames = framesByWindow[window] else { return nil }
        defer {
            if frames.isEmpty {
                framesByWindow.removeValue(forKey: window)
            } else {
                framesByWindow[window] = frames
            }
        }
        while let previous = frames.popLast() {
            if !previous.isClose(to: current, tolerance: 1) {
                return previous
            }
        }
        return nil
    }

    mutating func discardLatest(for window: WindowLayoutWindowKey) {
        guard var frames = framesByWindow[window] else { return }
        frames.removeLast()
        if frames.isEmpty {
            framesByWindow.removeValue(forKey: window)
        } else {
            framesByWindow[window] = frames
        }
    }

    mutating func removeStaleWindows(keeping activeWindows: WindowLayoutActiveWindows) {
        framesByWindow = framesByWindow.filter { activeWindows.contains($0.key) }
    }
}
