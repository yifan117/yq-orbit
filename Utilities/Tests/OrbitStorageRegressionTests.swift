// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20: check exact developer probe arguments.

enum OrbitStorageRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Probe = NotchPresentationProbeArgumentTests.Probe
        let order = ["--notch-presentation-test", "--media-layout", "--mission-control",
                     "--preview-notice", "--profile-only", "--quick-access-clicks"]
        suite.expect(Probe.Mode.allCases.map(\.rawValue) == order, "probe flags retain dispatch priority")
        for flag in order {
            let similar = [flag + "=1", flag.uppercased(), " " + flag, flag + " "]
            suite.expect(!Probe.isRequested(by: similar), "partial or altered \(flag) cannot enter a probe")
            suite.expect(Probe.isRequested(by: similar + [flag, flag]), "duplicate exact \(flag) still selects a probe")
        }
        suite.expect(!Probe.isRequested(by: ["--glass", "--capsule", "--capsule-fit"]),
                     "appearance modifiers do not request the presentation probe")
        suite.expect(!Probe.isRequested(by: []), "absent arguments do not launch a probe")
    }
}
