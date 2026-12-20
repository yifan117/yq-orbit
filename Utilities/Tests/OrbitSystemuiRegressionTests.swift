// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Created by YQ Software Solutions on 2026-12-20.

enum OrbitSystemuiRegressionTests {
    static func run(_ suite: TestSuite) {
        let samples: [(Double, Double, Double, Double)] = [
            (1, 1, 0, 60), (0, 1, 1, 180), (1, 0, 1, 300),
            (1, 0, 0.5, 330), (0.5, 1, 0, 90), (0, 0.5, 1, 210)
        ]
        for (r, g, b, degrees) in samples {
            let hsl = ColorValue.hsl(red: r, green: g, blue: b)
            suite.expect(hsl == (degrees, 1, 0.5), "HSL sector at \(degrees) degrees")
        }
        let limit = 0.000001
        let grey = ColorValue.hsl(red: 0, green: limit, blue: 0)
        suite.expect(grey == (0, 0, limit / 2), "chroma threshold is inclusive for neutrals")
        let green = ColorValue.hsl(red: 0, green: limit.nextUp, blue: 0)
        suite.expect(green.hue == 120 && green.saturation > 0.99, "first chromatic green above threshold")
        let pastel = ColorValue.hsl(red: 0.875, green: 0.625, blue: 0.75)
        suite.expect(pastel == (330, 0.5, 0.75), "upper lightness range limits available chroma")
    }
}
