// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 YQ Software Solutions
// Modified by YQ Software Solutions on 2026-12-20. Exercise input routing with the simulated HAL.

import Combine
import CoreAudio
import Foundation

enum OrbitDevicesRegressionTests {
    private typealias Fixture = MixerInputVolumeContract
    private typealias HAL = Fixture.HAL
    private typealias Manager = Fixture.AudioInputDeviceManager
    private typealias Queue = Fixture.DispatchQueue

    static func run(_ suite: TestSuite) {
        defer { HAL.reset() }
        channelLayout(suite)
        interruptedGain(suite)
        preferredChanges(suite)
        directSelection(suite)
        partialRegistration(suite)
    }

    private static func channelLayout(_ suite: TestSuite) {
        HAL.reset()
        HAL.streamChannels[10] = [0, 1, 2]
        let controls = Manager.channelInputVolumeAddresses(for: 10)
        suite.expect(controls.map(\.mElement) == [1, 2, 3] && controls.allSatisfy {
            $0.mSelector == kAudioDevicePropertyVolumeScalar && $0.mScope == kAudioDevicePropertyScopeInput
        }, "channel numbering spans nonempty input buffers and skips the main element")
        let size = UInt32(AudioBufferList.sizeInBytes(maximumBuffers: 3))
        for bytes in [0, size - 1, size + 1] {
            HAL.returnedLayoutBytes[10] = bytes
            suite.expect(Manager.channelInputVolumeAddresses(for: 10).isEmpty,
                         "an inconsistent layout of \(bytes) bytes cannot supply channel controls")
        }
        HAL.returnedLayoutBytes[10] = nil
        HAL.readFails.insert(HAL.key(10, 0, kAudioDevicePropertyStreamConfiguration))
        suite.expect(Manager.channelInputVolumeAddresses(for: 10).isEmpty,
                     "a successful size query alone cannot establish the channels")
    }

    private static func interruptedGain(_ suite: TestSuite) {
        HAL.reset()
        HAL.streamChannels[10] = [1, 1]
        let first = HAL.key(10, 1), second = HAL.key(10, 2)
        HAL.levels = [first: 0.5, second: 0.25]
        let manager = Manager()
        manager.start()
        Queue.drain()
        HAL.afterWrite = { HAL.uids[10] = "replacement" }
        manager.setInputVolume(0.875)
        suite.expect(manager.inputVolume == 0.875 && HAL.writes.isEmpty,
                     "the slider responds before any hardware write")
        Queue.drain()
        suite.expect(HAL.writes == [first] && HAL.levels[second] == 0.25,
                     "an object reused between channels cannot receive the rest of the gesture")
        HAL.uids[10] = nil
        manager.setInputVolume(0.125)
        manager.setCurrentInputDeviceUID("device-10")
        Queue.drain()
        suite.expect(HAL.writes == [first], "reselecting the active input cancels queued gain without switching")
        manager.stop()
    }

    private static var defaultInput: Fixture.Key {
        HAL.key(AudioObjectID(kAudioObjectSystemObject), 0, kAudioHardwarePropertyDefaultInputDevice,
                scope: kAudioObjectPropertyScopeGlobal)
    }

    private static func preferredChanges(_ suite: TestSuite) {
        HAL.reset()
        HAL.devices = [10, 20, 30]
        HAL.virtual = [20]
        let manager = Manager()
        manager.start()
        Queue.drain()
        let original = manager.inputDevices
        HAL.writeFails = [defaultInput]
        manager.setPreferredInputDeviceUID("device-20")
        // The picker resets its previous error synchronously. Observe the queued attempts.
        var errors: [String?] = []
        let observation = manager.$lastError.dropFirst().sink { errors.append($0) }
        defer { observation.cancel() }
        Queue.drain()
        manager.start()
        Queue.drain()
        suite.expect(errors == ["OSStatus -1"] && manager.currentInputDeviceUID == "device-10"
                     && manager.inputDevices == original && !manager.applyingPreferred,
                     "repeated preferred writes report one error and preserve the current default")
        HAL.writeFails = []
        manager.start()
        Queue.drain()
        suite.expect(errors == ["OSStatus -1", nil] && manager.currentInputDeviceUID == "device-20"
                     && manager.effectiveInputDeviceUID == "device-20",
                     "a successful retry clears the error and selects the preferred microphone")
        suite.expect(manager.inputDevices.map(\.audioObjectID) == original.map(\.audioObjectID)
                     && manager.inputDevices.map(\.priorityTier) == original.map(\.priorityTier)
                     && manager.inputDevices.filter(\.isDefault).map(\.audioObjectID) == [20],
                     "the default flag moves without reordering or retiering rows")
        manager.setPreferredInputDeviceUID("device-30")
        Queue.drain()
        suite.expect(HAL.current == 30, "a second temporary preference can supersede the first")
        manager.stop()
        suite.expect(HAL.current == 10, "stopping restores the route from before either override")
    }

    private static func directSelection(_ suite: TestSuite) {
        HAL.reset()
        HAL.devices = [10, 20, 30]
        let manager = Manager()
        manager.start()
        Queue.drain()
        manager.setPreferredInputDeviceUID("device-20")
        Queue.drain()
        manager.setInputPriorityActive(true)
        Queue.drain()
        HAL.writeFails = [defaultInput]
        manager.setCurrentInputDeviceUID("device-30")
        Queue.drain()
        suite.expect(manager.lastError == "OSStatus -1" && manager.inputDeviceBeforeOverride == "device-10"
                     && manager.appliedInputDeviceUID == "device-20",
                     "a failed direct pick retains the previous restoration record")
        HAL.writeFails = []
        HAL.ignoreWrites = true
        manager.setCurrentInputDeviceUID("device-30")
        manager.halQueue.run()
        Queue.main.run()
        suite.expect(manager.lastError == nil && manager.inputDeviceBeforeOverride == nil
                     && manager.appliedInputDeviceUID == nil && manager.currentInputDeviceUID == "device-20",
                     "an accepted pick retires restoration without predicting the new default")
        Queue.drain()
        suite.expect(manager.currentInputDeviceUID == "device-20" && manager.preferredInputDeviceUID == "device-20",
                     "the picker follows hardware when it ignores a successful request")
        HAL.ignoreWrites = false
        manager.setCurrentInputDeviceUID("device-30")
        Queue.drain()
        manager.stop()
        suite.expect(HAL.current == 30 && !manager.inputPriorityIsActive
                     && Fixture.UserDefaults.standard.string(forKey: Fixture.DefaultsKey.preferredInputDevice) == "device-20",
                     "priority leaves the new system choice and dormant preference intact on stop")
    }

    private static func partialRegistration(_ suite: TestSuite) {
        HAL.reset()
        HAL.failedListenerKeys = [defaultInput]
        HAL.levels[HAL.key(10)] = 0.5
        let manager = Manager()
        manager.start()
        Queue.drain()
        let live = HAL.listeners
        manager.setPreferredInputDeviceUID("absent")
        Queue.drain()
        manager.start()
        manager.halQueue.run()
        manager.stop()
        manager.stop()
        Queue.drain()
        suite.expect(live.count == 2 && Set(HAL.listenerRemovals) == live
                     && HAL.listenerRemovals.count == live.count && HAL.listeners.isEmpty,
                     "repeated stops remove only installed volume and system listeners once")
        suite.expect(manager.inputDevices.isEmpty && manager.inputVolume == nil && !manager.preferredUnavailable,
                     "a completed sweep waiting on the main queue cannot repopulate a stopped manager")
    }
}
