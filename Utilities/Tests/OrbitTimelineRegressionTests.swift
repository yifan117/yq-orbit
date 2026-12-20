// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// YQ modification 2026-12-20 — Add recording timeline regression coverage.

import Foundation

enum OrbitTimelineRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Timeline = RecorderTimeline
        typealias Motion = RecorderMotion
        let trim = RecorderSupport.Trim(start: 1, end: 8)
        let cuts: [Timeline.Cut] = [.init(start: 3, end: 5), .init(start: 2, end: 3),
                                    .init(start: 7, end: 10), .init(start: 5.5, end: 5.51)]
        let valid = Timeline.normalized(cuts: cuts, duration: 8)
        suite.expect(Timeline.keptRanges(trim: trim, cuts: valid) == [1...2, 5...7],
                     "Touching cuts merge before the trim is applied and tiny cuts are ignored")
        suite.expect(Timeline.sourceTime(forOutput: 1, trim: trim, cuts: valid) == 2
                     && Timeline.sourceTime(forOutput: 1.25, trim: trim, cuts: valid) == 5.25,
                     "The join keeps the earlier endpoint and the next frame skips ahead")
        suite.expect(Timeline.outputTime(forSource: 5, trim: trim, cuts: valid) == 1
                     && Timeline.outputTime(forSource: 4, trim: trim, cuts: valid) == nil,
                     "Only the endpoints of a cut can map to its join")
        let left = Timeline.ZoomSegment(start: 0, end: 2, amount: 2)
        let right = Timeline.ZoomSegment(start: 2, end: 4, amount: 3, focusX: 1, focusY: 0)
        let zooms = [left, right]
        suite.expect(Timeline.zoomState(at: 2, segments: zooms).amount == 2
                     && Timeline.zoomState(at: 2.1, segments: zooms).focus == right.focus,
                     "The next zoom takes priority over the previous fade after the join")
        let events: [Motion.Click] = [.init(time: 1, isDown: true), .init(time: 7, isDown: true)]
        let generated = Motion.zoomSegments(clicks: events, typingTimes: [11, 8, 6], duration: 20)
        suite.expect(generated.count == 2 && generated[0].end == 7.4 && generated[1].end == 12.4,
                     "Typing extends the most recent eligible zoom even when their tails overlap")
        let samples: [Motion.Sample] = [
            .init(time: 0, point: .zero),
            .init(time: 0.5, point: CGPoint(x: 1, y: 1), shapeIndex: 1),
            .init(time: 0.5, point: CGPoint(x: 0, y: 1), shapeIndex: 2, isPointerVisible: false)
        ]
        suite.expect(Motion.resampled(samples, frameRate: 4, duration: 1)[1] == CGPoint(x: 0.5, y: 0.5)
                     && Motion.resampledShapes(samples, frameRate: 4, duration: 1) == [0, 0, 2, 2]
                     && Motion.resampledVisibility(samples, frameRate: 4, duration: 1) == [true, true, false, false],
                     "Only position interpolates and the final simultaneous sample wins")
        let doc = RecorderEditDocument(trimStart: 1, trimEnd: 8, exportSpeed: 2, cuts: cuts,
                                       blurs: [.init(start: 5, end: 6)])
        suite.expect(doc.exportDuration(duration: 8) == 1.5,
                     "Playback speed applies after trimming and cutting")
        let plan = RecorderComposer.makePlan(document: doc, track: RecorderPointerTrack(samples: samples),
                                             sourceSize: CGSize(width: 128, height: 72),
                                             frameRate: 4, duration: 8)
        suite.expect(plan?.positions.count == 12 && plan?.blurCovers.first?.count == 12
                     && plan?.blurCovers.first?[4] == false && plan?.blurCovers.first?[5] == true,
                     "A privacy region after a cut follows the source clock on the unscaled plan")
        let legacy = RecorderEditDocument.decoded(Data(#"{"trimStart":1,"pointerSize":null}"#.utf8))
        suite.expect(legacy == RecorderEditDocument(trimStart: 1),
                     "Missing and null fields inherit the same defaults as a new document")
        suite.expect(RecorderEditDocument.decoded(doc.encoded()) == doc,
                     "All edit data survives a round trip including unsanitised cuts")
        let malformed = Data(#"{"trimStart":1,"showsPointer":0}"#.utf8)
        suite.expect(RecorderEditDocument.decoded(malformed) == RecorderEditDocument(),
                     "A field of the wrong type rejects the entire document")
        let raw = doc.applying(.raw)
        suite.expect(raw.matches(.raw) && raw.cuts == doc.cuts && raw.blurs == doc.blurs
                     && raw.exportSpeed == 2 && !raw.zoomEnabled,
                     "Changing a look preserves the timeline, privacy regions and export speed")
        let removed = RecorderEditDocument(cuts: [.init(start: 0, end: 3)])
        suite.expect(RecorderComposer.makePlan(document: removed, track: RecorderPointerTrack(),
                                              sourceSize: CGSize(width: 120, height: 80),
                                              frameRate: 30, duration: 3) == nil,
                     "A fully cut recording has no frames to compose")
        let held = [Motion.Click(time: 0.5, isDown: true), Motion.Click(time: 1.5, isDown: false)]
        suite.expect(Motion.anchorWeight(at: 1, clicks: held) == 1
                     && Motion.pressScale(at: 1, clicks: held) == Motion.pressPunchScale
                     && Motion.ringProgress(at: 1, clicks: held) == nil,
                     "A drag outlasts its ring and keeps both position and scale anchored")
        let reserve = RecorderSupport.minimumFreeBytesToContinue
        suite.expect(RecorderTakeStore.canImport(fileSize: 1, availableBytes: reserve + 1)
                     && !RecorderTakeStore.canImport(fileSize: 2, availableBytes: reserve + 1),
                     "The reserve can be met exactly but may not be spent")
    }
}
