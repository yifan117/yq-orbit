// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions on 2026-12-20: group diagnostic findings and share sensor selection.

import AppKit
import IOKit.pwr_mgt

/// Temperature families used by both diagnostics. Only the dump includes battery readings.
private enum TemperatureFamily {
    case processor, graphics, battery

    static func chip(_ name: String) -> Self? {
        if name.hasPrefix("Tg") { return .graphics }
        return name.hasPrefix("Te") || name.hasPrefix("Tp") ? .processor : nil
    }

    static func sensor(_ name: String) -> Self? {
        if let family = chip(name) { return family }
        return name.range(of: "^TB[0-9]T$", options: .regularExpression) == nil ? nil : .battery
    }
}

/// Quick subsystem check, run with `YQUtilities --selftest`.
enum SelfTest {
    private struct Report {
        var failures: [String] = []
        var warnings: [String] = []

        mutating func checkMemory() {
            guard let reading = SystemInfo.memoryUsage() else {
                failures.append("memory reading")
                return
            }
            let components = [reading.used, reading.appUsed, reading.compressed, reading.cached]
            if reading.total == 0 || components.contains(where: { $0 > reading.total }) {
                failures.append("memory bounds")
            } else if reading.used == 0 {
                // A VM can classify everything as reclaimable.
                warnings.append("memory usage unavailable")
            }
            if reading.swapUsed == nil { failures.append("swap memory reading") }
        }

        mutating func checkSensors() {
            guard let client = SMCClient() else {
                warnings.append("AppleSMC unavailable")
                return
            }
            let keys = client.keys { TemperatureFamily.chip($0) != nil }
            guard !keys.isEmpty else {
                warnings.append("no SMC temperature keys")
                return
            }
            // Exercise every matching key even if an earlier read succeeded.
            var readable = 0
            for key in keys where client.readValue(key) != nil { readable += 1 }
            if readable == 0 { warnings.append("SMC keys found but unreadable") }
        }

        mutating func checkCounters() {
            let first = NetworkSampler.readCounters()
            let last = NetworkSampler.readCounters()
            switch (first, last) {
            case let (start?, finish?):
                if start.received > finish.received || start.sent > finish.sent {
                    failures.append("network counters decreased")
                }
            default:
                warnings.append("network counters unavailable")
            }

            let hasCounters = !DiskSampler.readCounters().isEmpty
            let volumes = DiskSampler().sample(now: ProcessInfo.processInfo.systemUptime)
            if !hasCounters { warnings.append("disk counters unavailable") }
            if volumes.isEmpty { warnings.append("no mounted disk volumes found") }
            if PowerSampler(smc: SMCClient()).sample().isEmpty {
                warnings.append("no power metrics on this Mac")
            }
        }

        mutating func checkDefaults(_ store: UserDefaults) {
            let key = "selftest"
            store.set("ok", forKey: key)
            defer { store.removeObject(forKey: key) }
            if store.string(forKey: key) != "ok" { failures.append("UserDefaults") }
        }

        mutating func checkSymbols() {
            let canvas = BlackHoleGlyph.pointSize
            for style in KeepAwakeActiveIcon.allCases {
                let label = "Keep Awake icon \(style.rawValue)"
                if let icon = BlackHoleGlyph.activeImage(style: style, tint: .orange) {
                    if icon.size != canvas { failures.append("Keep Awake icon size \(style.rawValue)") }
                    if inkTouchesEdge(of: icon) { failures.append(label + " is clipped by its canvas") }
                } else {
                    failures.append(label)
                }
            }
            for symbol in Defaults.menuBarIconGallery {
                let label = "menu bar gallery symbol \(symbol)"
                if let mark = BlackHoleGlyph.customMark(named: symbol) {
                    if mark.size != canvas || inkTouchesEdge(of: mark) {
                        failures.append(label + " does not fit its canvas")
                    }
                } else {
                    failures.append(label)
                }
            }
            let unknown = "yqutilities.missing.symbol"
            guard BlackHoleGlyph.customMark(named: unknown) == nil,
                  BlackHoleGlyph.mark(symbolName: unknown) === BlackHoleGlyph.mark(symbolName: "") else {
                failures.append("unknown menu bar symbol does not fall back to the glyph")
                return
            }
        }

        mutating func checkGlyphAsset() {
            guard Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png") != nil else {
                warnings.append("menu bar glyph asset not bundled")
                return
            }
            let images = BlackHoleGlyph.mark(symbolName: "")?.representations ?? []
            guard let smallest = images.min(by: { $0.pixelsWide < $1.pixelsWide }) else {
                failures.append("menu bar glyph representations")
                return
            }
            let width = Int(BlackHoleGlyph.pointSize.width)
            let height = Int(BlackHoleGlyph.pointSize.height)
            if (smallest.pixelsWide, smallest.pixelsHigh) != (width, height) {
                failures.append("menu bar glyph is \(smallest.pixelsWide)×\(smallest.pixelsHigh) px at 1x, expected \(width)×\(height)")
            }
        }

        func finish() -> Never {
            warnings.forEach { print("SELFTEST WARNING: \($0)") }
            let passed = failures.isEmpty
            print(passed ? "SELFTEST OK" : "SELFTEST FAILED: " + failures.joined(separator: ", "))
            exit(passed ? 0 : 1)
        }
    }

    static func runAndExit() -> Never {
        var report = Report()
        var assertion = IOPMAssertionID(0)
        let status = IOPMAssertionCreateWithName("PreventUserIdleSystemSleep" as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                "YQUtilities selftest" as CFString, &assertion)
        switch status {
        case kIOReturnSuccess: IOPMAssertionRelease(assertion)
        default: report.failures.append("power assertion (\(status))")
        }
        report.checkMemory()
        _ = SystemInfo.batterySnapshot()
        if SystemInfo.wallClockUptimeSeconds() == nil { report.failures.append("uptime reading") }
        report.checkSensors()
        if SymbolicHotKeys.liveEntries()?.isEmpty != false {
            report.warnings.append("symbolic hotkey table unavailable; shortcut conflicts fall back to the plist")
        }
        if #available(macOS 27, *), !AirPlayRouteManager.shared.isAvailable {
            report.warnings.append("AirPlay routing unavailable; the mixer does not offer AirPlay")
        }
        report.checkCounters()
        report.checkDefaults(.standard)
        report.checkSymbols()
        report.checkGlyphAsset()
        report.finish()
    }

    private static func inkTouchesEdge(of image: NSImage) -> Bool {
        let width = Int(image.size.width) * 2
        let height = Int(image.size.height) * 2
        guard width > 0, height > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()

        return borderHasInk(width: width, height: height) { x, y in
            bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0
        }
    }

    static func borderHasInk(width: Int, height: Int, alpha: (Int, Int) -> CGFloat) -> Bool {
        guard width > 0, height > 0 else { return false }
        if (0..<width).contains(where: { alpha($0, 0) > 0.05 || alpha($0, height - 1) > 0.05 }) {
            return true
        }
        // The corners were sampled with the horizontal edges.
        guard height > 2 else { return false }
        return (1..<(height - 1)).contains { alpha(0, $0) > 0.05 || alpha(width - 1, $0) > 0.05 }
    }
}

/// Prints the monitor's candidate sensors with their classification for --sensors.
enum SensorDump {
    static func runAndExit() -> Never {
        guard let client = SMCClient() else {
            print("AppleSMC unavailable")
            exit(1)
        }
        let keys = client.keys { TemperatureFamily.sensor($0) != nil }
        let platform = TemperatureSensorSelector.currentPlatform()
        let distinguishesCores = TemperatureSensorSelector.hasCPUCoreSet(platform: platform)
        func label(_ family: TemperatureFamily, _ name: String) -> String {
            switch family {
            case .battery: return "battery"
            case .graphics: return "gpu"
            case .processor where !distinguishesCores: return "cpu"
            case .processor:
                return TemperatureSensorSelector.isCPUCoreKey(name, platform: platform) ? "cpu-core" : "cpu-aux"
            }
        }
        let locale = Locale(identifier: "en_US_POSIX")
        print("component    key   type   °C")
        for key in keys.sorted(by: { $0.name < $1.name }) {
            if let degrees = client.readValue(key), degrees > 1 && degrees < 125,
               let family = TemperatureFamily.sensor(key.name) {
                let component = label(family, key.name) as NSString
                print(String(format: "%-11@  %@  %@  %6.2f", locale: locale, component, key.name, key.dataType, degrees))
            }
        }
        exit(0)
    }
}
