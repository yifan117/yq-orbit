// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified 20 December 2026 by YQ Software Solutions for Orbit Utilities.

import AppKit

/// A running Keep Awake session as a live activity of the closed island, for
/// those who turn it on. With the island standing in for the menu bar glyph,
/// it is the one sign left that the Mac is being kept awake.
enum NotchKeepAwakeSupport {
    /// The mark of the island's Keep Awake tile, filled as the active tile is.
    static let symbol = "cup.and.saucer.fill"
    /// Where a timed session shows its time left, one without an end shows this.
    static let openSymbol = "infinity"

    static func showsActivity(in defaults: UserDefaults = .standard) -> Bool {
        NotchSupport.isEnabled(in: defaults) && AppFeature.keepAwake.isAvailable(in: defaults)
            && defaults.bool(forKey: DefaultsKey.notchKeepAwakeActivity)
    }

    /// One reading determines both the text and the next minute boundary.
    private struct Reading {
        let minutes: Int
        let boundary: Date

        init(end: Date, now: Date) {
            let duration = end.timeIntervalSince(now)
            let rounded = duration.isFinite ? ceil(duration / 60) : 1
            minutes = Int(max(1, min(rounded, Double(Int32.max))))
            boundary = end.addingTimeInterval(-60 * TimeInterval(minutes))
        }

        func label(locale: Locale) -> String {
            let parts = minutes.quotientAndRemainder(dividingBy: 60)
            if parts.quotient > 0 {
                return NotchTimerSupport.hoursText(hours: parts.quotient, minutes: parts.remainder)
            }
            return NotchTimerSupport.compactText(TimeInterval(minutes * 60), locale: locale)
        }
    }

    static func minutesLeft(until end: Date, now: Date) -> Int {
        Reading(end: end, now: now).minutes
    }

    static func compactText(until end: Date, now: Date, locale: Locale) -> String {
        Reading(end: end, now: now).label(locale: locale)
    }

    static func tickStart(until end: Date, now: Date) -> Date {
        Reading(end: end, now: now).boundary
    }

    /// The wider of the two sides, the cup or the time left, drawn as the
    /// strip draws them, with the timer's clearance from the silhouette's
    /// curve and air beside the camera.
    static func stripWing(until end: Date?, now: Date, locale: Locale, in geometry: NotchGeometry) -> CGFloat {
        let provisional = geometry.compactTimerGeometry(showsDownloads: false,
                                                        wing: NotchTimerSupport.stripWingRange.lowerBound)
        let height = provisional.compactActivityContentHeight
        let textSize = NotchTimerSupport.stripTextSize(height: height)
        let reading = end.map {
            (NotchAgentSupport.readingShape(compactText(until: $0, now: now, locale: locale)) as NSString)
                .size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: textSize, weight: .medium)])
                .width.rounded(.up)
        } ?? symbolWidth(openSymbol, size: textSize)
        let iconSize = NotchTimerSupport.stripIconSize(height: height)
        let mark = symbolWidth(symbol, size: iconSize)
            + provisional.compactActivityEdgeInset(boxHeight: iconSize, radius: iconSize / 2)
        return max(reading + provisional.compactActivityEdgeInset(boxHeight: textSize * 0.72, radius: 0), mark)
            + NotchTimerSupport.stripCameraGap
    }

    /// Symbols draw wider than their point size. The island asks for its
    /// geometry on every layout, so each one is measured once per size.
    private struct Symbol: Hashable {
        let name: String
        let size: CGFloat
    }
    private static var measuredSymbols: [Symbol: CGFloat] = [:]

    static func symbolWidth(_ name: String, size: CGFloat) -> CGFloat {
        let key = Symbol(name: name, size: size)
        if let width = measuredSymbols[key] { return width }
        let width = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .medium))?
            .size.width.rounded(.up) ?? size
        measuredSymbols[key] = width
        return width
    }
}
