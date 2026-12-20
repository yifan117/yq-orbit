// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Modified by YQ Software Solutions, 20 December 2026.
// Modified by YQ Software Solutions, 20 December 2026. Complete telemetry validation.

import Foundation

struct FanControlFanReading: Codable, Equatable, Identifiable, Sendable {
    let index: Int
    let actualRPM: Double
    let minimumRPM: Double
    let maximumRPM: Double
    let targetRPM: Double
    let isManuallyControlled: Bool

    var id: Int { index }
}

enum FanControlMode: String, Codable, Sendable {
    case system
    case manual
    case curve
}

enum FanControlTemperatureSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case averageSoC
    case hottestSoC
    case averageCPU
    case hottestCPU
    case hottestGPU

    var id: String { rawValue }
}

struct FanControlTemperatureReading: Codable, Equatable, Sendable {
    let source: FanControlTemperatureSource
    let celsius: Double
}

struct FanControlTemperatureSample {
    let readings: [FanControlTemperatureReading]
    let gpuPoweredDown: Bool
}

struct FanControlCurvePoint: Codable, Equatable, Sendable {
    var temperature: Int
    var coolingLevel: Int
}

struct FanControlCurve: Codable, Equatable, Sendable {
    var sensor: FanControlTemperatureSource
    var points: [FanControlCurvePoint]
}

struct FanControlConfiguration: Codable, Equatable, Sendable {
    var mode: FanControlMode
    var manualLevel: Int
    var curves: [FanControlCurve]

    static let defaultCurve = FanControlCurve(
        sensor: .hottestSoC,
        points: [
            FanControlCurvePoint(temperature: 50, coolingLevel: 0),
            FanControlCurvePoint(temperature: 70, coolingLevel: 100),
        ]
    )

    static func manual(level: Int) -> FanControlConfiguration {
        FanControlConfiguration(mode: .manual, manualLevel: level,
                                curves: [])
    }

    static func curve(_ curves: [FanControlCurve]) -> FanControlConfiguration {
        FanControlConfiguration(mode: .curve,
                                manualLevel: FanControlPolicy.defaultCoolingLevel,
                                curves: curves)
    }

    static func encodeCurves(_ curves: [FanControlCurve]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(curves) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decodeCurves(_ value: String) -> [FanControlCurve]? {
        guard let data = value.data(using: .utf8),
              let curves = try? JSONDecoder().decode([FanControlCurve].self, from: data),
              FanControlPolicy.validCurves(curves) else { return nil }
        return curves
    }

    static var defaultCurvesStorage: String {
        encodeCurves([defaultCurve]) ?? "[]"
    }
}

struct FanControlSnapshot: Codable, Equatable, Sendable {
    var fans: [FanControlFanReading]
    var isCooling: Bool
    var endsAt: Date?
    var stopReason: FanControlStopReason?
    var coolingLevel: Int?
    var configuration: FanControlConfiguration?
    var temperatures: [FanControlTemperatureReading]?
    var gpuPoweredDown: Bool?

    static let empty = FanControlSnapshot(fans: [], isCooling: false,
                                          endsAt: nil, stopReason: nil,
                                          coolingLevel: nil,
                                          configuration: nil,
                                          temperatures: nil)

    var availableTemperatureSources: Set<FanControlTemperatureSource> {
        var sources = Set((temperatures ?? []).map(\.source))
        if gpuPoweredDown == true { sources.insert(.hottestGPU) }
        return sources
    }
}

enum FanControlStopReason: String, Codable, Equatable, Sendable {
    case timeLimit
    case appDisconnected
    case heartbeatLost
    case hardwareChanged
    case thermalPressure
    case temperatureUnavailable
    case recovery
}

enum FanControlErrorCode: String, Codable, Equatable, Error, Sendable {
    case noFans
    case unsupportedHardware
    case alreadyControlled
    case authorizationRequired
    case helperUnavailable
    case controlFailed
}

struct FanControlResponse: Codable, Equatable, Sendable {
    // Advertised by status even if the helper cannot read fan telemetry.
    var supportsUnregisterPreparation: Bool?
    let succeeded: Bool
    let snapshot: FanControlSnapshot
    let error: FanControlErrorCode?
    // Advertised by an accepted Apply. Older helpers omit this key.
    let supportsOwnedRestore: Bool?
    // Present only when this request caused the stop. The snapshot is global.
    let localStopReason: FanControlStopReason?
    // The failed Apply made no manual change or rolled its own writes back.
    let retryableApply: Bool?

    static func success(_ snapshot: FanControlSnapshot,
                        supportsOwnedRestore: Bool? = nil) -> FanControlResponse {
        FanControlResponse(succeeded: true, snapshot: snapshot, error: nil,
                           supportsOwnedRestore: supportsOwnedRestore, localStopReason: nil, retryableApply: nil)
    }

    static func failure(_ error: FanControlErrorCode,
                        snapshot: FanControlSnapshot = .empty,
                        localStopReason: FanControlStopReason? = nil,
                        retryableApply: Bool? = nil) -> FanControlResponse {
        FanControlResponse(succeeded: false, snapshot: snapshot, error: error,
                           supportsOwnedRestore: nil, localStopReason: localStopReason, retryableApply: retryableApply)
    }
}

enum FanControlPolicy {
    /// Retained only for the legacy XPC entry point used by older app builds.
    static let coolingDuration: TimeInterval = 15 * 60
    static let heartbeatLimit: TimeInterval = 7
    static let verificationFailureLimit = 3
    static let temperatureFailureLimit = 3
    static let maximumFanCount = 8
    static let maximumSaneRPM = 20_000.0
    static let minimumCoolingLevel = 0
    static let maximumCoolingLevel = 100
    static let coolingLevelStep = 5
    static let defaultCoolingLevel = maximumCoolingLevel
    static let minimumCurveTemperature = 20
    static let maximumCurveTemperature = 110
    static let minimumCurvePointCount = 2
    static let maximumCurvePointCount = 8
    static let maximumCurveCount = FanControlTemperatureSource.allCases.count
    static let curveHysteresis = 2.0

    static func isAutomaticMode(_ mode: UInt8) -> Bool {
        mode == 0 || mode == 3
    }

    static func fanCount(from value: Double) -> Int? {
        guard let count = Int(exactly: value.rounded()),
              (1...maximumFanCount).contains(count),
              abs(Double(count) - value) < 0.001 else { return nil }
        return count
    }

    static func validBounds(minimum: Double, maximum: Double) -> Bool {
        minimum.isFinite && maximum.isFinite
            && minimum >= 0 && maximum > minimum && maximum <= maximumSaneRPM
    }

    static func validReading(_ value: Double) -> Bool {
        value.isFinite && value >= 0 && value <= maximumSaneRPM
    }

    static func validCoolingLevel(_ level: Int) -> Bool {
        (minimumCoolingLevel...maximumCoolingLevel).contains(level)
            && level.isMultiple(of: coolingLevelStep)
    }

    static func targetRPMMatches(target: Double, expected: Double) -> Bool {
        target.isFinite && expected.isFinite
            && abs(target - expected) <= max(2, expected * 0.001)
    }

    /// Not every Mac exposes `Ftst`. Where it is present the unlock write has to
    /// succeed; where it is absent there is nothing to force and nothing to fail.
    static func forceTestSatisfied(keyExists: Bool, writeSucceeded: Bool) -> Bool {
        !keyExists || writeSucceeded
    }

    static func coolingTargetRPM(minimum: Double, maximum: Double,
                                 level: Int) -> Double? {
        guard validBounds(minimum: minimum, maximum: maximum),
              validCoolingLevel(level) else { return nil }
        return minimum + (maximum - minimum) * Double(level) / 100
    }

    static func validConfiguration(_ configuration: FanControlConfiguration) -> Bool {
        switch configuration.mode {
        case .system:
            return true
        case .manual:
            return validCoolingLevel(configuration.manualLevel)
        case .curve:
            return validCurves(configuration.curves)
        }
    }

    static func validCurves(_ curves: [FanControlCurve]) -> Bool {
        guard (1...maximumCurveCount).contains(curves.count) else { return false }
        var seen = Set<FanControlTemperatureSource>()
        return curves.allSatisfy { seen.insert($0.sensor).inserted && validCurve($0) }
    }

    static func validCurve(_ curve: FanControlCurve) -> Bool {
        let points = curve.points
        let temperatures = minimumCurveTemperature...maximumCurveTemperature
        guard (minimumCurvePointCount...maximumCurvePointCount).contains(points.count),
              points.allSatisfy({ temperatures.contains($0.temperature) && validCoolingLevel($0.coolingLevel) })
        else { return false }
        return segments(points).allSatisfy { $0.span > 0 && $0.start.coolingLevel <= $0.end.coolingLevel }
    }

    private struct Segment {
        let start: FanControlCurvePoint
        let end: FanControlCurvePoint
        var span: Int { end.temperature - start.temperature }

        func level(at temperature: Double) -> Double {
            let fraction = (temperature - Double(start.temperature)) / Double(span)
            let rise = end.coolingLevel - start.coolingLevel
            return Double(start.coolingLevel) + Double(rise) * fraction
        }
    }

    private static func segments(_ points: [FanControlCurvePoint]) -> some Sequence<Segment> {
        zip(points, points.dropFirst()).lazy.map { Segment(start: $0, end: $1) }
    }

    private static func editorPoint(_ temperature: Int, _ level: Double) -> FanControlCurvePoint {
        let units = (level / Double(coolingLevelStep)).rounded()
        return .init(temperature: temperature, coolingLevel: Int(units) * coolingLevelStep)
    }

    static func nextCurvePoint(for points: [FanControlCurvePoint]) -> FanControlCurvePoint? {
        guard points.count < maximumCurvePointCount, var hot = points.last,
              var cold = points.first else { return nil }
        // Keep the first of equally wide intervals. For odd widths the two
        // coordinates round independently in the automatic point editor.
        let widest = segments(points).reduce(nil as Segment?) { best, next in
            next.span > (best?.span ?? 1) ? next : best
        }
        if let gap = widest {
            return editorPoint(gap.start.temperature + gap.span / 2,
                               Double(gap.start.coolingLevel + gap.end.coolingLevel) / 2)
        }
        if hot.temperature < maximumCurveTemperature {
            hot.temperature = min(hot.temperature + 10, maximumCurveTemperature)
            return hot
        }
        guard cold.temperature > minimumCurveTemperature else { return nil }
        cold.temperature = max(cold.temperature - 10, minimumCurveTemperature)
        return cold
    }

    static func addingCurvePoint(to points: [FanControlCurvePoint]) -> [FanControlCurvePoint]? {
        guard let point = nextCurvePoint(for: points) else { return nil }
        let result = (points + [point]).sorted { $0.temperature < $1.temperature }
        return validCurve(.init(sensor: .hottestSoC, points: result)) ? result : nil
    }

    static func addingCurvePoint(to points: [FanControlCurvePoint],
                                 at temperature: Int) -> [FanControlCurvePoint]? {
        guard points.count < maximumCurvePointCount else { return nil }
        let left = points.prefix { $0.temperature <= temperature }
        let right = points.dropFirst(left.count)
        guard let a = left.last, let b = right.first, a.temperature != temperature else { return nil }
        let level = Segment(start: a, end: b).level(at: Double(temperature))
        return Array(left) + [editorPoint(temperature, level)] + right
    }

    static func curveCoolingLevel(curves: [FanControlCurve],
                                  temperatures: [FanControlTemperatureReading],
                                  gpuPoweredDown: Bool = false,
                                  previousLevel: Int? = nil) -> Int? {
        guard validCurves(curves) else { return nil }
        var latest = [FanControlTemperatureSource: Double]()
        for reading in temperatures { latest[reading.source] = reading.celsius }

        // A missing sensor invalidates the entire request. Only a confirmed
        // sleeping GPU may use the low endpoint without a reading.
        func demand(offset: Double) -> Int? {
            var peak = minimumCoolingLevel
            for curve in curves {
                if let sample = latest[curve.sensor] {
                    let celsius = sample + offset
                    guard validTemperature(celsius) else { return nil }
                    peak = max(peak, interpolatedCoolingLevel(points: curve.points, temperature: celsius))
                } else if gpuPoweredDown && curve.sensor == .hottestGPU {
                    peak = max(peak, curve.points[0].coolingLevel)
                } else {
                    return nil
                }
            }
            return peak
        }

        guard let level = demand(offset: 0) else { return nil }
        guard let previousLevel, previousLevel > level else { return level }
        // Re-evaluate only for a decrease. A high reading may become invalid
        // after the offset even when the actual sample was safe to use.
        guard let warm = demand(offset: curveHysteresis) else { return nil }
        return max(level, min(previousLevel, warm))
    }

    static func interpolatedCoolingLevel(points: [FanControlCurvePoint],
                                         temperature: Double) -> Int {
        guard let first = points.first, let last = points.last else { return minimumCoolingLevel }
        if temperature <= Double(first.temperature) { return first.coolingLevel }
        guard temperature < Double(last.temperature),
              let segment = segments(points).first(where: { Double($0.end.temperature) >= temperature })
        else { return last.coolingLevel }
        // Cooling rounds up, unlike point editing. Ignore floating point
        // residue at a step boundary.
        let units = segment.level(at: temperature) / Double(coolingLevelStep)
        let level = Int((units - 1e-9).rounded(.up)) * coolingLevelStep
        return min(max(level, minimumCoolingLevel), maximumCoolingLevel)
    }

    static func validTemperature(_ value: Double) -> Bool {
        value.isFinite && value >= 1 && value < 125
    }

    /// On MacBookPro18,3 these four keys reported 0.0 and 9.2 °C (to one
    /// decimal place) during GPU sleep. Other M1 layouts can return zeros
    /// when no working GPU sensor is available.
    static func gpuIsPoweredDown(modelIdentifier: String?,
                                 readings: [(key: String, value: Double?)]) -> Bool {
        guard modelIdentifier == "MacBookPro18,3", readings.count == 4 else { return false }
        var missing: Set<String> = ["Tg04", "Tg05", "Tg0C", "Tg0D"]
        for (key, sample) in readings {
            guard let sample, missing.remove(key) != nil else { return false }
            switch key {
            case "Tg04", "Tg0C": if sample != 0 { return false }
            default: if (sample * 10).rounded() != 92 { return false }
            }
        }
        return missing.isEmpty
    }

    private struct TemperatureStats {
        var count = 0
        var total = 0.0
        var peak = 0.0

        mutating func include(_ value: Double) {
            count += 1
            total += value
            peak = max(peak, value)
        }

        func readings(average: FanControlTemperatureSource,
                      hottest: FanControlTemperatureSource) -> [FanControlTemperatureReading] {
            guard count > 0 else { return [] }
            return [.init(source: average, celsius: total / Double(count)),
                    .init(source: hottest, celsius: peak)]
        }
    }

    static func aggregatedTemperatures(
        cpuReadings: [(key: String, value: Double)],
        gpuReadings: [Double],
        platform: CPUTemperaturePlatform
    ) -> [FanControlTemperatureReading] {
        func usable(_ value: Double) -> Bool {
            validTemperature(value) && value >= TemperatureSensorSelector.minimumChipTemperature
        }
        var cpu = TemperatureStats()
        let mapped = TemperatureSensorSelector.hasCPUCoreSet(platform: platform)
        for (key, sample) in cpuReadings where usable(sample) {
            let accept = mapped ? TemperatureSensorSelector.isCPUCoreKey(key, platform: platform)
                                : platform == .generic
            if accept { cpu.include(sample) }
        }
        var chip = cpu
        var gpuPeak: Double?
        for sample in gpuReadings where usable(sample) {
            chip.include(sample)
            gpuPeak = max(sample, gpuPeak ?? sample)
        }
        var result = chip.readings(average: .averageSoC, hottest: .hottestSoC)
        result += cpu.readings(average: .averageCPU, hottest: .hottestCPU)
        if let gpuPeak { result.append(.init(source: .hottestGPU, celsius: gpuPeak)) }
        return result
    }

    static func telemetryReadings(expectedCount: Int,
                                  readings: [Double?]) -> [Double]? {
        guard readings.count == expectedCount, (1...maximumFanCount).contains(expectedCount) else { return nil }
        var speeds: [Double] = []
        for reading in readings {
            guard let reading, validReading(reading) else { return nil }
            speeds.append(reading)
        }
        return speeds
    }

    static func menuBarValue(for speeds: [Double]) -> String? {
        var label = ""
        for speed in speeds {
            guard validReading(speed) else { return nil }
            if !label.isEmpty { label.append("/") }
            label += String(Int(speed.rounded()))
        }
        return label.isEmpty ? nil : label
    }

    static func menuBarWidthUnits(fanCount: Int) -> Int {
        guard (1...maximumFanCount).contains(fanCount) else { return 0 }
        return 7 + fanCount * 5 + (fanCount - 1)
    }

    static func restoreReason(now: Date,
                              endsAt: Date?,
                              heartbeatAge: TimeInterval,
                              verificationFailures: Int,
                              temperatureFailures: Int = 0,
                              thermalState: ProcessInfo.ThermalState) -> FanControlStopReason? {
        // A session ending normally takes precedence over faults on the same tick.
        if let deadline = endsAt, deadline <= now { return .timeLimit }
        if heartbeatAge > heartbeatLimit { return .heartbeatLost }

        // Prefer a lost target over missing telemetry when both fail together.
        switch (verificationFailures, temperatureFailures) {
        case (verificationFailureLimit..., _): return .hardwareChanged
        case (_, temperatureFailureLimit...): return .temperatureUnavailable
        default: break
        }
        switch thermalState {
        case .serious, .critical: return .thermalPressure
        default: return nil
        }
    }
}

enum SMCValueCodec {
    // Type tags include padding. Only the float and ioft formats use
    // little-endian storage. Validate the width before interpreting bits.
    private enum Format: String {
        case float = "flt ", quarter = "fpe2", signed = "sp78"
        case byte = "ui8 ", word = "ui16", long = "ui32", fixed = "ioft"

        var width: Int {
            switch self {
            case .byte: return 1
            case .word, .signed, .quarter: return 2
            case .long, .float: return 4
            case .fixed: return 8
            }
        }
    }

    static func decode(_ bytes: [UInt8], type: String) -> Double? {
        guard let format = Format(rawValue: type), bytes.count == format.width else { return nil }
        func append(_ bits: UInt64, _ byte: UInt8) -> UInt64 { (bits << 8) | UInt64(byte) }
        switch format {
        case .float:
            let bits = bytes.reversed().reduce(0, append)
            let sample = Float(bitPattern: UInt32(bits))
            return sample.isFinite ? Double(sample) : nil
        case .fixed:
            return Double(bytes.reversed().reduce(0, append)) / 65536
        case .signed:
            return Double(Int16(truncatingIfNeeded: bytes.reduce(0, append))) / 256
        case .quarter:
            return Double(bytes.reduce(0, append)) / 4
        case .byte, .word, .long:
            return Double(bytes.reduce(0, append))
        }
    }

    static func encode(_ value: Double, type: String, size: Int) -> [UInt8]? {
        guard let format = Format(rawValue: type), size == format.width,
              value.isFinite, value >= 0 else { return nil }
        func bytes<T: FixedWidthInteger>(_ word: T?) -> [UInt8]? {
            guard let word else { return nil }
            return withUnsafeBytes(of: word) { Array($0) }
        }
        switch format {
        case .float:
            let sample = Float(value)
            return sample.isFinite ? bytes(sample.bitPattern.littleEndian) : nil
        case .quarter: return bytes(UInt16(exactly: (value * 4).rounded())?.bigEndian)
        case .byte: return bytes(UInt8(exactly: value))
        case .word: return bytes(UInt16(exactly: value)?.bigEndian)
        case .long: return bytes(UInt32(exactly: value)?.bigEndian)
        case .signed, .fixed: return nil
        }
    }
}
