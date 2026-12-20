// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Added by YQ Software Solutions on 2026-12-20.

extension Engine {
    static func check(_ suite: TestSuite) {
        let error = NSError(domain: SCStreamErrorDomain, code: SCStreamError.Code.userDeclined.rawValue)
        for running in [false, true] {
            let engine = Engine(), current = SCStream()
            engine.stream = current
            _ = engine.lifecycle.beginStart()
            if running { _ = engine.lifecycle.didStart() }
            engine.stream(SCStream(), didStopWithError: error)
            suite.expect(engine.stream === current && engine.lifecycle.acceptsSamples,
                         "A stale stream cannot end a different capture")
            engine.stream(current, didStopWithError: error)
            engine.stream(current, didStopWithError: error)
            suite.expect(engine.stream == nil && engine.failures.isEmpty,
                         "Capture closes synchronously before delegate delivery")
            Tasks.main.drain()
            suite.expect(engine.failures == [.permissionDenied], "Report the first error exactly once")
        }
        let stopped = Engine(), stream = SCStream()
        stopped.stream = stream
        stopped.lifecycle.stop()
        stopped.stream(stream, didStopWithError: error)
        Tasks.main.drain()
        suite.expect(stopped.failures.isEmpty, "An explicit stop owns its own completion")
    }
}

extension Mic {
    static func check(_ suite: TestSuite) async {
        let mic = Mic()
        mic.observers = [1, 2].map { _ in
            NotificationCenter.default.addObserver(forName: .init("failure"), object: nil, queue: nil) { _ in
                preconditionFailure("The session notified a stale microphone observer")
            }
        }
        await mic.stop()
        mic.targetClock = 2
        await mic.stop()
        suite.expect(mic.stops == 1 && mic.targetClock == nil, "Even an idle stop clears the target clock")
    }
}

extension Tap {
    @available(macOS 14.4, *)
    static func check(_ suite: TestSuite) async {
        let queue = DispatchQueue(label: "test.tap")
        own = nil
        suite.expect(Tap(queue: queue, pid: nil) == nil, "Never record without an own-process exclusion")
        own = 9
        let waiting = Tap(queue: queue, pid: 42)!
        let started = await waiting.start(synchronizingTo: 5)
        suite.expect(started && waiting.clock == 5 && waiting.events == ["output", "watch"],
                     "A silent app succeeds with just the listeners")
        processes = [99]
        suite.expect(Tap(queue: queue, pid: 42) == nil, "A refused app tap fails construction")
        processes = [3, 4]
        let app = Tap(queue: queue, pid: 42)!
        app.buildOK = false
        let failed = await app.start(synchronizingTo: 6)
        suite.expect(!failed && app.events == ["app [3, 4]", "level", "build", "output", "watch"],
                     "A failed reader still installs watches and reports failure")
        let video = Tap(queue: queue, pid: nil)!
        let ready = await video.start(synchronizingTo: 7)
        suite.expect(ready && video.events.first == "global", "A display uses the global tap")
        var lost = 0
        queue.sync {
            video.onReaderLost = { lost += 1 }
            video.buildOK = false
            rate = 44_100
            video.rebuildPipelineIfChanged()
            video.rebuildPipelineIfChanged()
        }
        suite.expect(lost == 1 && video.events.suffix(2) == ["end", "build"],
                     "A failed rate rebuild falls back once even if the route notifies again")
        let cancelled = Tap(queue: queue, pid: nil)!
        cancelled.stopped = true
        let inactive = await cancelled.start(synchronizingTo: 8)
        suite.expect(!inactive && cancelled.events == ["global"], "Cancelled startup installs no reader")

        destroy(aggregateID: 0, ioProc: 1, tapID: 0)
        suite.expect(teardownQueue.pending.isEmpty, "Orphaned IO proc has no owning device")
        destroy(aggregateID: 8, ioProc: 12, tapID: 9)
        destroy(aggregateID: 0, ioProc: 3, tapID: 10)
        destroy(aggregateID: 11, ioProc: nil, tapID: 0)
        suite.expect(destroyed.isEmpty, "Device destruction stays off the calling queue")
        teardownQueue.drain()
        suite.expect(destroyed == ["io 12 on 8", "device 8", "tap 9", "tap 10", "device 11"],
                     "Release the IO proc before its device and the device before its tap")
    }

    static func samples(_ suite: TestSuite) {
        let format = format(sampleRate: 48_000, channels: 2)!
        let start = CMTime(value: 1, timescale: 3)
        var pcm: [Float] = [0.5, -0.5, 0, 1]
        let sample = pcm.withUnsafeMutableBytes { data -> CMSampleBuffer in
            func copy(_ size: Int) -> CMSampleBuffer? {
                let buffer = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(size), mData: data.baseAddress)
                return sampleBuffer(from: buffer, format: format, timescale: 48_000, time: start)
            }
            suite.expect(copy(7) == nil, "Less than a complete stereo frame is dropped")
            let copyOfData = copy(data.count)!
            data.storeBytes(of: Float.zero, as: Float.self)
            return copyOfData
        }
        suite.expect(sample.numSamples == 2 && sample.presentationTimeStamp == start
                     && sample.duration == CMTime(value: 2, timescale: 48_000),
                     "Stereo frames have one sample duration each and preserve the input timestamp")
        var values = [Float]()
        withSamples(of: sample) { values = Array(UnsafeBufferPointer(start: $0, count: $1)) }
        suite.expect(values == [0.5, -0.5, 0, 1], "The sample owns a copy after device buffer reuse")
    }
}

extension Service {
    static func check(_ suite: TestSuite) {
        let service = Service(), store = RecorderTakeStore.shared, access = Permissions.shared
        service.isAwaitingMicrophone = true
        suite.expect(!service.prepareForSelection() && access.requests.isEmpty, "Busy selection cannot prompt")
        service.isAwaitingMicrophone = false
        suite.expect(!service.prepareForSelection() && access.requests == ["screen"], "Screen access comes first")
        access.screenRecording = true
        suite.expect(!service.prepareForSelection() && access.requests == ["screen", "accessibility"]
                     && store.queries == 0, "Accessibility precedes storage")
        access.accessibility = true
        store.bytes = RecorderSupport.minimumFreeBytesToStart - 1
        suite.expect(!service.prepareForSelection() && service.warnings == 1, "Insufficient space warns")
        store.bytes += 1
        suite.expect(service.prepareForSelection(), "Exact startup threshold permits selection")

        let region = RecorderSupport.Region(displayID: 1, windowID: nil,
            pixelRect: CGRect(x: 0, y: 0, width: 64, height: 64), anchorRect: .zero, scale: 1)
        let guide = service.indicator!
        service.beginRecording(region: region, generation: 1)
        suite.expect(guide.events == ["hide"] && service.indicator == nil && QuickToolHUD.messages == ["failed"],
                     "Failed take allocation dismisses the guide")
        service.indicator = Indicator()
        let first = RecorderTakeStore.Take(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        let second = RecorderTakeStore.Take(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)
        store.next = first
        service.beginRecording(region: region, generation: 1)
        service.pendingStartGeneration = 2
        store.next = second
        service.beginRecording(region: region, generation: 2)
        let late = RecorderWriter()
        RecorderWriter.replies.removeFirst()(late)
        suite.expect(late.cancelled && store.deleted == [first.id] && service.isPreparingRecording,
                     "Late writer cleanup preserves the new reservation")
        RecorderWriter.replies.removeFirst()(RecorderWriter())
        let session = service.session!, indicator = service.indicator!
        suite.expect(session.take.id == second.id, "The current writer starts the correct take")
        var orphan: Service? = Service()
        let released = { [weak orphan] in orphan == nil }
        store.next = first
        orphan?.beginRecording(region: region, generation: 1)
        orphan = nil
        let abandoned = RecorderWriter()
        RecorderWriter.replies.removeFirst()(abandoned)
        suite.expect(released() && abandoned.cancelled && store.deleted == [first.id, first.id],
                     "Writer preparation does not retain a discarded service or leak its take")

        session.accepts = false
        service.togglePause()
        suite.expect(!service.isPaused && indicator.events.isEmpty, "Rejected pause leaves controls untouched")
        session.accepts = true
        service.togglePause()
        session.isPaused = true
        service.togglePause()
        suite.expect(session.calls == ["pause", "pause", "resume"] && !service.isPaused
                     && indicator.events == ["0:07", "paused", "0:07", "playing"],
                     "Accepted transitions refresh elapsed time before pause controls")

        store.bytes = RecorderSupport.minimumFreeBytesToContinue
        service.checkDiskSpace()
        service.checkDiskSpace()
        suite.expect(Tasks.worker.pending.count == 1, "Space probes do not overlap")
        Tasks.worker.drain()
        Tasks.main.drain()
        suite.expect(!service.isCheckingDisk && service.stops.isEmpty, "Exact continuation threshold is safe")
        store.bytes -= 1
        service.checkDiskSpace()
        Tasks.worker.drain()
        service.session = RecorderSession(take: first, region: region, writer: RecorderWriter(),
                                         pauseClock: RecorderWriter.clock!, capturesSystemAudio: true,
                                         capturesMicrophone: false)
        Tasks.main.drain()
        suite.expect(!service.isCheckingDisk && service.stops.isEmpty, "A late low result releases only the slot")
        service.checkDiskSpace()
        Tasks.worker.drain()
        suite.expect(service.stops.isEmpty && service.isCheckingDisk, "Only main queue delivery can stop the take")
        Tasks.main.drain()
        suite.expect(service.stops == ["low"], "The current take stops below the continuation threshold")
    }
}

@main
enum Checks {
    static func main() async {
        let suite = TestSuite()
        Engine.check(suite)
        await Mic.check(suite)
        if #available(macOS 14.4, *) { await Tap.check(suite) }
        Tap.samples(suite)
        Service.check(suite)
        OrbitStreamsRegressionTests.run(suite)
        suite.finish()
    }
}
