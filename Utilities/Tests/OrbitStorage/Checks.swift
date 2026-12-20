// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20: exercise motion and border decisions.

    static func run(_ suite: TestSuite) {
        let frame = CGRect(x: 10, y: 20, width: 100, height: 40)
        suite.expect(matchesNativeFrame(frame.offsetBy(dx: -0.5, dy: 0.5), frame), "inclusive rounding")
        suite.expect(!matchesNativeFrame(frame.offsetBy(dx: 0, dy: 0.51), frame), "excess vertical error")
        suite.expect(!matchesNativeFrame(frame.insetBy(dx: 0.3, dy: 0), frame), "excess width error")
        let wide = frame.insetBy(dx: -20, dy: 0)
        for (old, new) in [(wide, frame), (frame, wide), (frame, frame)] {
            suite.expect(followsDestination(from: old, to: new, top: 60, margin: 5) {
                $0.y == 60 && $0.x <= new.maxX
            }, "destination accepts its own edge")
        }
        suite.expect(!followsDestination(from: wide, to: frame, top: 60, margin: 5) { _ in true },
                     "obsolete edge no longer belongs to a shrinking island")
        suite.expect(!followsDestination(from: frame, to: wide, top: 60, margin: 5) { $0.x <= frame.maxX },
                     "growth cannot wait for the painted edge")
        var motion = MotionSamples()
        var issues: [String] = []
        var visits = 0
        for index in 0..<3 {
            motion.record(window: frame, visible: frame, canvas: index == 1 ? .zero : frame.size,
                          stage: index == 1 ? wide.size : frame.size, top: 60.5, contentTop: 60,
                          limit: index == 2 ? 39 : nil, failures: &issues) {
                visits += 1
                return false
            }
        }
        suite.expect(motion.count == 3 && visits == 1 && issues.count == 2, "stationary hover is reported once")
        suite.expect(motion.summary().count == 2, "canvas and stage changes survive a subsequent stable frame")

        let center = CGPoint(x: 3, y: 4)
        for side in NotchQuickAccessSide.allCases {
            let control = Control(center: center, side: side)
            let gap = control.inward(28)
            suite.expect(gap.x == (side == .bottom ? 3 : side == .left ? 31 : -25)
                         && gap.y == (side == .bottom ? 32 : 4), "control gap direction")
            var points = 0
            let miss = control.firstMiss(radius: 20) { _ in points += 1; return points != 8 }
            suite.expect(miss == 7 && points == 8, "first missed sector ends the search")
            points = 0
            let all = control.firstMiss(radius: 20) { point in
                points += 1
                return abs(hypot(point.x - center.x, point.y - center.y) - 20) < 0.001
            }
            suite.expect(all == nil && points == 16, "sixteen points on the rim")
        }
        let heights: [CGFloat] = [0, 1, 1.5, 3, 7, 9, 10]
        suite.expect(Resize(start: 0, heights: heights).intermediate(to: 10) == 3, "opening skips endpoint margins")
        suite.expect(Resize(start: 10, heights: heights).intermediate(to: 0) == 3, "closing uses the same margins")
        suite.expect(Resize(start: 3, heights: heights).intermediate(to: 3) == 0, "no motion")
        let selected = first(1, children: { $0 == 1 ? [2, 3] : $0 == 2 ? [4] : [] }) { $0 > 2 }
        suite.expect(selected == 4, "first matching descendant precedes later siblings")

        for width in 1...5 {
            for height in 1...5 {
                for x in 0..<width {
                    for y in 0..<height {
                        let detected = SelfTest.borderHasInk(width: width, height: height) { i, j in
                            x == i && y == j ? 0.051 : 0.05
                        }
                        let edge = x == 0 || y == 0 || x == width - 1 || y == height - 1
                        suite.expect(detected == edge, "threshold and border at \(x),\(y) in \(width)×\(height)")
                    }
                }
            }
        }
    }
