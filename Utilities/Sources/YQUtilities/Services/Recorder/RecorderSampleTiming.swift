// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// YQ modification 2026-12-20 — Translate sample timing entries with the Core Media Swift API.

import CoreMedia

enum RecorderSampleTiming {
    static func converted(_ sampleBuffer: CMSampleBuffer,
                          from sourceClock: CMClockOrTimebase,
                          to targetClock: CMClockOrTimebase) -> CMSampleBuffer? {
        let presentation = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let target = CMSyncConvertTime(presentation, from: sourceClock, to: targetClock)
        return retimed(sampleBuffer, to: target)
    }

    /// Shift timestamps without changing the cadence. A timing entry's duration
    /// is per sample, even when that entry describes an entire PCM buffer.
    static func retimed(_ sampleBuffer: CMSampleBuffer, to time: CMTime) -> CMSampleBuffer? {
        let origin = sampleBuffer.presentationTimeStamp
        guard origin.isNumeric, time.isNumeric,
              let entries = try? sampleBuffer.sampleTimingInfos(), !entries.isEmpty else { return nil }
        let delta = time - origin
        func translated(_ stamp: CMTime) -> CMTime {
            stamp.isNumeric ? stamp + delta : stamp
        }
        let shifted = entries.map {
            CMSampleTimingInfo(duration: $0.duration,
                               presentationTimeStamp: translated($0.presentationTimeStamp),
                               decodeTimeStamp: translated($0.decodeTimeStamp))
        }
        return try? CMSampleBuffer(copying: sampleBuffer, withNewTiming: shifted)
    }
}
