// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Check secure input probes and translucent pixel sampling.

import AppKit

enum OrbitBindingsRegressionTests {
    static func run(_ suite: TestSuite) {
        var probes = [pid_t]()
        func lead(_ read: SecureInputSupport.RegistryRead, enabled: Bool = true) -> SecureInputSupport.Holder {
            SecureInputSupport.holder(isEnabled: enabled, read: read, ownPid: 42, runningApp: { pid in
                probes.append(pid)
                switch pid {
                case 1: return ("Orbit", 42)
                case 2: return ("Editor", 7)
                default: return ("", 9)
                }
            }, isProcessAlive: { pid in probes.append(-pid); return pid == 3 })
        }
        suite.expect(lead(.holder(1), enabled: false) == .off && lead(.unavailable) == .unknown
                     && lead(.noHolder) == .unattributed && lead(.holder(-2)) == .unattributed
                     && lead(.holder(0)) == .unattributed && probes.isEmpty,
                     "inactive or invalid registry entries never trigger process lookups")
        suite.expect(lead(.holder(1)) == .unknown && lead(.holder(2)) == .app(name: "Editor", pid: 7)
                     && probes == [1, 2], "attribution and self-exclusion use the resolved app PID")
        suite.expect(lead(.holder(3)) == .unknown && lead(.holder(4)) == .unattributed
                     && probes.suffix(4) == [3, -3, 4, -4], "unnamed apps check the recorded PID for liveness")

        let bytes = Data([255, 0, 0, 255, 0, 128, 0, 128])
        let image = CGImage(width: 1, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.displayP3)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        let color = QuickToolsSupport.sampledColor(in: image, x: 0, y: 1)
        suite.expect(color?.colorSpace == .displayP3 && color?.greenComponent == 1,
                     "sampling uses the requested row and preserves the wide gamut profile")
        suite.expectClose(Double(color?.alphaComponent ?? 0), 128.0 / 255, "sampling preserves partial opacity")
        suite.expect(QuickToolsSupport.sampledColor(in: image, x: 1, y: 0) == nil
                     && QuickToolsSupport.sampledColor(in: image, x: 0, y: -1) == nil,
                     "sampling outside the image returns no colour")
    }
}
