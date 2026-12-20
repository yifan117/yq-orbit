// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Cover capture boundaries, edit clocks and missing GIF frames.

import CoreMedia
import Foundation

enum OrbitMoviesRegressionTests {
    static func run(_ suite: TestSuite) {
        let gate = RecorderStartGate()
        suite.expect(gate.begin() && !gate.begin(), "one startup owns the capture")
        gate.finish()
        suite.expect(gate.begin() && gate.cancelAndClaimStop(), "a drained start may begin until closed")
        gate.finish()
        suite.expect(!gate.begin() && !gate.claimStartFailure() && !gate.isAuthorized,
                     "finishing cannot reopen a cancelled writer")
        let failed = RecorderStartGate()
        suite.expect(failed.claimStartFailure() && !failed.cancelAndClaimStop(),
                     "failure can claim the writer before any stream starts")

        let region = RecorderSupport.Region(displayID: 1, windowID: nil,
                                            pixelRect: CGRect(x: 100, y: 80, width: 400, height: 200),
                                            anchorRect: .zero, scale: 2)
        let display = CGPoint(x: -800, y: 100)
        suite.expect(region.displayPointRect == CGRect(x: 50, y: 40, width: 200, height: 100)
                     && region.pointerPosition(CGPoint(x: -650, y: 190), displayOrigin: display)
                        == CGPoint(x: 0.5, y: 0.5), "pointer and stream share display-local geometry")
        suite.expect(region.pointerPosition(CGPoint(x: -800, y: 240), displayOrigin: display)
                     == CGPoint(x: -0.25, y: 1), "the pointer may move beyond the captured area")

        var clock = RecorderPauseTimeline()
        clock.pause(at: 2)
        clock.resume(at: 4)
        clock.pause(at: 7)
        suite.expect(clock.elapsed(since: 3, at: 20) == 3 && clock.eventTime(7, since: 3) == nil,
                     "an origin inside a closed pause and an open pause clip independently")
        suite.expect(clock.sampleTime(start: 1, duration: 1, since: 0) == 1
                     && clock.sampleTime(start: 1, duration: 1.01, since: 0) == nil
                     && clock.sampleTime(start: 4, duration: 3, since: 0) == 2,
                     "touching a pause is allowed, crossing it discards the whole buffer")
        clock.resume(at: 6)
        suite.expect(clock.eventTime(7, since: 0) == 5
                     && clock.sampleTime(start: 6, duration: 2, since: 0) == nil,
                     "a backwards resume makes a zero-length boundary without losing elapsed time")

        let map = RecorderTimeline.TimeMap(trim: .init(start: 1, end: 14),
                                           cuts: [.init(start: 2, end: 7), .init(start: 8, end: 12)])
        suite.expect(map.output(at: 4) == nil && map.seekOffset(for: 4) == 0
                     && map.seekOffset(for: 5) == 1 && map.seekOffset(for: 13) == 3,
                     "gap seeks prefer the earlier start on a tie and keep in-range offsets")
        suite.expect(map.seekOffset(for: 15) == 2
                     && RecorderTimeline.TimeMap(trim: .init(start: 0, end: 0), cuts: [])
                        .seekOffset(for: 0) == nil, "seeks beyond the trim use the last surviving start")

        func seconds(_ value: Int64) -> CMTime { CMTime(value: value, timescale: 1) }
        let window = CMTimeRange(start: seconds(5), duration: seconds(4))
        let audio = CMTimeRange(start: seconds(7), duration: seconds(6))
        let slice = RecorderComposition.audioSlice(window: window, track: audio, output: seconds(2))
        suite.expect(slice?.start == seconds(4) && slice?.range.duration == seconds(2),
                     "audio entering a kept span late retains the leading silence at a cut")
        suite.expect(RecorderComposition.audioSlice(window: window, track: .invalid, output: .zero) == nil,
                     "unknown audio ranges contribute no edit")

        let now = Date(timeIntervalSinceReferenceDate: 500)
        func link(_ id: String, _ seconds: Double, _ marker: String) -> RecordingShareRecord {
            .init(id: id, endpoint: RecordingSharingSupport.productionEndpoint,
                  expiresAt: now.addingTimeInterval(seconds), deleteToken: marker)
        }
        let active = RecordingSharingSupport.activeRecords([
            link("a", 20, "old"), link("b", 10, "first"), link("b", 10, "same"),
            link("a", 30, "latest"), link("c", 0, "expired"), link("d", 40, "deleted")
        ], excluding: ["d"], at: now)
        suite.expect(active.map(\.deleteToken) == ["first", "latest"],
                     "share refresh drops expired and deleted links and keeps the first on equal expiry")

        var recovery = RecorderExporter.GIFRecovery<Int>()
        let input: [Int?] = [nil, nil, 4, nil, 8, nil]
        var pixels = [Int]()
        var slots = [Int]()
        for (index, frame) in input.enumerated() {
            guard let batch = recovery.receive(frame, at: index) else { continue }
            slots.append(contentsOf: batch.positions)
            pixels.append(contentsOf: repeatElement(batch.frame, count: batch.positions.count))
        }
        suite.expect(slots == Array(input.indices) && pixels == [4, 4, 4, 4, 8, 8],
                     "every GIF edit slot survives missing first, middle and final frames")
        var empty = RecorderExporter.GIFRecovery<Int>()
        suite.expect(empty.receive(nil, at: 0) == nil && !empty.hasFrames,
                     "a generator with no decoded image cannot publish an empty GIF")
    }
}
