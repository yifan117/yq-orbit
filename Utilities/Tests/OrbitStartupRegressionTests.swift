// SPDX-License-Identifier: GPL-3.0-or-later
// YQ Software Solutions, 20 December 2026.

import AppKit

enum OrbitStartupRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Placement = StatusItemAnchorSupport
        let display = CGRect(x: -800, y: 100, width: 800, height: 620)
        let stale = CGRect(x: -150, y: 694, width: 32, height: 26)
        let drawn = stale.offsetBy(dx: -300, dy: 0)
        let point = CGPoint(x: -131, y: 705)
        func hit(_ frame: CGRect, flipped: Bool) -> CGPoint? {
            Placement.statusItemPoint(point, on: display, accessibilityFrame: frame, reportedFrame: stale,
                                      bounds: CGRect(x: 4, y: 1, width: 24, height: 20), flipped: flipped)
        }
        suite.expect(hit(drawn, flipped: false) == nil, "an old slot cannot capture a miss on a valid drawn icon")
        suite.expect(hit(.zero, flipped: false) == CGPoint(x: 19, y: 9), "missing accessibility uses the window")
        suite.expect(hit(.zero, flipped: true) == CGPoint(x: 19, y: 13), "only vertical offset flips")
        let panel = Placement.pinnedPanelFrame(size: CGSize(width: 830, height: 700), anchorMidX: -2,
                                               anchorTop: 540, visibleFrame: display)
        suite.expect(panel == CGRect(x: -815, y: 20, width: 830, height: 700),
                     "oversized panels preserve their top and centre on negative-origin screens")
        suite.expect(!Placement.handbackWouldSwitchDesktop(windowSpaces: [[], [3], [4, 9]], visibleSpaces: [9]),
                     "a visible multi-space window permits handback")
        suite.expect(Placement.handbackWouldSwitchDesktop(windowSpaces: [[], [3], [4]], visibleSpaces: [9]),
                     "empty surfaces do not invalidate hidden windows")

        typealias Spacing = MenuBarSpacingSupport
        suite.expect(Spacing.digitMatchedReserve(for: "↑٣.2 MB", minimumDigits: 4) == "↑888.8 MB",
                     "compact padding precedes the first digit and preserves the prefix")
        suite.expect(Spacing.digitMatchedReserve(for: "—", minimumDigits: 8) == "—", "missing values stay narrow")
        let label = "OrbitStartupRegressionTests"
        _ = Spacing.compactReserve(label: label, value: "100%")
        suite.expect(Spacing.compactReserve(label: label, value: "7%") == "888%", "per-label width survives a dip")
        let image = NSImage(size: NSSize(width: 12, height: 9))
        func title(_ image: NSImage, padding: CGFloat = 0, suffix: String = " ") -> NSAttributedString {
            let item = NSTextAttachment()
            item.image = image
            item.bounds = NSRect(origin: .zero, size: image.size)
            item.lineLayoutPadding = padding
            let text = NSMutableAttributedString(attachment: item)
            text.append(NSAttributedString(string: suffix))
            return text
        }
        let current = title(image)
        suite.expect(Spacing.metricTitleMatches(title(image), current: current), "cached wrappers can be replaced")
        suite.expect(!Spacing.metricTitleMatches(title(image, padding: 1), current: current), "padding affects layout")
        suite.expect(!Spacing.metricTitleMatches(title(image, suffix: "x"), current: current), "text still matters")
        suite.expect(!Spacing.metricTitleMatches(title(NSImage(size: image.size)), current: current),
                     "same size does not imply the same cached drawing")

        typealias Bar = MenuBarUsageBarSupport
        suite.expect(Bar.sanitizedColorHex(" #aa0fc8\n", fallback: "bad") == "#AA0FC8", "hex canonicalisation")
        suite.expect(Bar.sanitizedColorHex("１２３４５６", fallback: "ab00ff") == "#AB00FF", "ASCII digits only")
        let rgb = Bar.rgb(for: "#04aBcF", fallback: "")
        suite.expect(Bar.hex(red: rgb.red, green: rgb.green, blue: rgb.blue) == "#04ABCF", "colour round trip")
        suite.expect(Bar.fillLevel(for: .infinity, steps: 17) == 0, "invalid readings cannot fill the gauge")
    }
}
