// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions

import CoreAudio
import Foundation

enum OrbitVolumesRegressionTests {
    static func run(_ suite: TestSuite) {
        let mixer = SoundOutputSwitchContract.Mixer()
        mixer.outputDevices = [.init(uid: "one", canBeDefaultOutput: true),
                               .init(uid: "two", canBeDefaultOutput: true),
                               .init(uid: "app", canBeDefaultOutput: false)]
        mixer.currentOutputDeviceUID = "one"
        suite.expect(mixer.switchToNextSoundOutput(in: ["missing", " one ", "one", "app"])
                     && mixer.switchedTo.isEmpty, "aliases of the sole eligible output do not cause a write")
        suite.expect(!mixer.switchToNextSoundOutput(in: ["app", "missing", " "]),
                     "a per-app route cannot satisfy a system switch")
        suite.expect(mixer.switchToNextSoundOutput(in: [" two ", "one", "one", "app"])
                     && mixer.switchedTo == ["two"], "wraparound respects the first eligible saved choice")

        guard #available(macOS 14.4, *) else { return }
        typealias Level = MixerLevelCompensationContract
        typealias HAL = Level.HAL
        let saved = (HAL.registrations, HAL.removalAttempts, HAL.removalStatus, HAL.processes)
        defer { (HAL.registrations, HAL.removalAttempts, HAL.removalStatus, HAL.processes) = saved }
        HAL.removalStatus = kAudioHardwareUnspecifiedError
        HAL.processes = [78, 79]
        HAL.removalAttempts = []
        let watch = Level.LevelCompensationWatch.started(everyProcessExcept: []) { _ in }
        watch.queue.run()
        let token = watch.client
        watch.stop()
        watch.stop()
        suite.expect(HAL.removalAttempts.isEmpty, "stopping never removes listeners on the caller's thread")
        Level.TapGainEngine.teardownQueue.run()
        suite.expect(HAL.removalAttempts.dropLast().sorted() == [78, 79]
                     && HAL.removalAttempts.last == AudioObjectID(kAudioObjectSystemObject)
                     && watch.listenedObjects.isEmpty && !watch.listensToProcessList,
                     "refused removals still unwind all listeners once, ending with the process list")
        suite.expect(token != nil && AudioListenerClients.owner(of: token) == nil,
                     "an orphaned HAL callback has no live owner")
    }
}
