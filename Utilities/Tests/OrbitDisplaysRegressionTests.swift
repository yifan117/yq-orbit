// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions, 20 December 2026.

import Foundation

enum OrbitDisplaysRegressionTests {
    static func run(_ suite: TestSuite) {
        displayOwnership(suite)
        monitorKeys(suite)
        boost(suite)
        cooling(suite)
        formats(suite)
    }

    private static func displayOwnership(_ suite: TestSuite) {
        typealias Display = BrightnessSupport
        let scores = [(1, 10, 8), (1, 20, 6), (2, 20, 6), (2, 30, 3), (3, 30, 3),
                      (4, 10, 7), (4, 40, 1), (3, 30, 3), (1, 50, 4), (5, 50, 2)]
        let expected = [1: 10, 2: 20, 3: 30, 4: 40]
        suite.expect(Display.assignServices(scores: scores) == expected,
                     "a chain of tied services resolves without reviving a weaker claim")
        suite.expect(Display.assignServices(scores: Array(scores.reversed())) == expected,
                     "resolution is independent of discovery order")
        suite.expect(Display.speakerService(for: 2, scores: scores) == nil,
                     "speaker writes cannot use a tie resolved only by another assignment")
        suite.expect(Display.speakerService(for: 1, scores: scores) == 10,
                     "a mutually strongest speaker match is usable")
        let duplicate = "12:77:63"
        var memory = Display.BacklightMemory()
        _ = memory.discover([1: duplicate])
        memory.record(0.25, for: 1, fingerprint: duplicate)
        suite.expect(memory.discover([1: duplicate, 2: duplicate]).isEmpty,
                     "a new duplicate invalidates local levels for the group")
        memory.record(0.75, for: 2, fingerprint: duplicate)
        suite.expect(memory.discover([2: duplicate, 1: duplicate]) == [1, 2],
                     "stable duplicate connections keep their own levels")
        _ = memory.discover([2: duplicate])
        suite.expect(memory.level(for: 2, fingerprint: duplicate) == nil && !memory.canReconnect(duplicate),
                     "removing a twin cannot restore its shared fingerprint")
    }

    private static func monitorKeys(_ suite: TestSuite) {
        let keys = MonitorVolumeKeySettings(minimumPercent: 30, maximumPercent: 70)
        suite.expect(keys.boundedStep(from: 0, maximum: 10, to: 0.01) == 1,
                     "a key below the floor moves one tick towards the range")
        suite.expect(keys.boundedStep(from: 10, maximum: 10, to: 0.99) == 9,
                     "a key above the ceiling moves one tick towards the range")
        suite.expect(keys.boundedStep(from: 1, maximum: 1, to: 0) == nil,
                     "a scale with no allowed ticks rejects a change")
        typealias Display = BrightnessSupport
        var needsUnmute = false
        var confirmedZero = false
        var writes = [UInt8]()
        var volume: UInt16 = 0
        var mute: UInt16 = 1
        let result = Display.applySpeakerChange(
            .toggleMute, hasNativeMute: true, unmutesLeavingZero: false, muteVersion: nil,
            hasEndpointID: true, keySettings: keys, unmuteCeiling: keys.ceiling(for:),
            canVerifyUnmute: { true }, needsUnmute: &needsUnmute, confirmedZeroUnmute: &confirmedZero,
            read: { $0 == Display.audioVolumeCode ? (volume, 10) : (mute, 2) },
            write: { code, value in
                writes.append(code)
                if code == Display.audioVolumeCode { volume = value }
                else {
                    mute = value
                    if value == Display.audioUnmutedValue { volume = 9 }
                }
                return value
            })
        suite.expect(result == nil && mute == 1 && writes == [0x62, 0x8D, 0x8D],
                     "a loud firmware default after unmute triggers a verified re-mute")
    }

    private static func boost(_ suite: TestSuite) {
        typealias Boost = ExtraBrightnessSupport
        let reference = Boost.panelReference(model: "Mac14,5")
        var history = Boost.BoostHistory()
        func tick(_ headroom: Double, immediate: Bool = false) {
            history.update(level: 1, current: headroom, potential: 16, reference: reference, immediate: immediate)
        }
        tick(3.2, immediate: true)
        let full = history.factor
        suite.expect(abs(full - 1.58) < 0.000001, "the slider bypasses the upward ramp")
        for _ in 0..<3 { tick(1) }
        suite.expect(history.factor == full, "three missing grants retain the boost")
        tick(1)
        suite.expect(abs(history.factor - 1.46) < 0.000001, "the fourth missing grant begins a gradual decrease")
        tick(3.2)
        tick(1)
        suite.expect(abs(history.factor - 1.49) < 0.000001, "one engaged sample resets the grace period")
    }

    private static func cooling(_ suite: TestSuite) {
        typealias Policy = FanControlPolicy
        let points = [FanControlCurvePoint(temperature: 40, coolingLevel: 10),
                      FanControlCurvePoint(temperature: 45, coolingLevel: 35),
                      FanControlCurvePoint(temperature: 50, coolingLevel: 60)]
        suite.expect(Policy.nextCurvePoint(for: points) == .init(temperature: 42, coolingLevel: 25),
                     "automatic insertion uses the first widest interval and rounds each coordinate separately")
        suite.expect(Policy.addingCurvePoint(to: points, at: 42)?[1].coolingLevel == 20,
                     "manual insertion interpolates at the requested temperature")
        let curves = [FanControlCurve(sensor: .hottestGPU, points: points),
                      FanControlConfiguration.defaultCurve]
        let readings = [FanControlTemperatureReading(source: .hottestSoC, celsius: 65),
                        FanControlTemperatureReading(source: .hottestSoC, celsius: 50)]
        suite.expect(Policy.curveCoolingLevel(curves: curves, temperatures: readings,
                                              gpuPoweredDown: true, previousLevel: 35) == 10,
                     "a sleeping GPU contributes its first point alongside the latest CPU estimate")
        let invalid = readings + [.init(source: .hottestGPU, celsius: 124)]
        suite.expect(Policy.curveCoolingLevel(curves: curves, temperatures: invalid,
                                              gpuPoweredDown: true, previousLevel: 80) == nil,
                     "a hysteresis sample outside the usable range fails closed")
        let manual = FanControlConfiguration.manual(level: 35)
        let saved = #"{"releasedConfiguration":{"curves":[],"manualLevel":35,"mode":"manual"}}"#
        suite.expect(FanControlConfiguration.encodeResume(manual) == saved &&
                     FanControlConfiguration.decodeResume(saved) == manual,
                     "the confirmed-release envelope remains stable across restart")
        suite.expect(FanControlConfiguration.decodeResume(saved.replacingOccurrences(of: "35", with: "36")) == nil,
                     "a stored manual setting must pass the same validation as a new one")
    }

    private static func formats(_ suite: TestSuite) {
        typealias Codec = SMCValueCodec
        suite.expect(Codec.encode(65536, type: "ui32", size: 4) == [0, 1, 0, 0],
                     "integer SMC writes use network byte order")
        suite.expect(Codec.decode([0, 0, 128, 63], type: "flt ") == 1,
                     "SMC float values are little endian")
        suite.expect(Codec.decode([0xff, 0x80], type: "sp78") == -0.5,
                     "signed fixed point preserves negative fractional readings")
        suite.expect(Codec.decode([0, 128, 1, 0, 0, 0, 0, 0], type: "ioft") == 1.5,
                     "ioft preserves all fractional bits")
        suite.expect(Codec.encode(16383.875, type: "fpe2", size: 2) == nil &&
                     Codec.encode(16383.75, type: "fpe2", size: 2) == [255, 255],
                     "a rounded quarter-unit overflow cannot wrap a fan target")
    }
}
