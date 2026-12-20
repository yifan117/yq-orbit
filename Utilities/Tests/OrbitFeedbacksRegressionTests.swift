// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum OrbitFeedbacksRegressionTests {
    static func run(_ suite: TestSuite) {
        typealias Fixture = MixerUniversalRoutingContract
        let preferences = Fixture.Preferences.standard
        let key = DefaultsKey.mixerCallAppVolumeEnabled
        let oldIDs = preferences.arrays[key]
        let oldLevels = preferences.savedLevels
        defer {
            preferences.arrays[key] = oldIDs
            preferences.savedLevels = oldLevels
        }

        let mixer = Fixture.Mixer()
        let id = "com.hnc.Discord"
        let other = Fixture.row()
        var call = Fixture.row("process:22", persistenceID: id, bypassed: true)
        call.supportsVolumeOverride = true
        call.pendingVolume = .init(safeVolume: 0.3, keepingUnityTap: true)
        call.mutedRequest = 0.7
        call.defaultChange = .init(previousUID: "speakers", targetUID: "airpods")
        call.awaitingOutput = true
        call.universalOutputRouteUID = "airpods"
        mixer.apps = [other, call]
        mixer.volumes = [id: 0.6]
        mixer.savedRoutes = [id: "offline"]
        preferences.arrays[key] = ["com.microsoft.Teams2", "com.microsoft.teams2", "invalid"]

        var stale = call
        stale.volumeControlID = UUID()
        mixer.setCallAppVolumeControl(true, for: stale)
        stale = call
        stale.effectiveOutputDeviceUID = "speakers"
        mixer.setCallAppVolumeControl(true, for: stale)
        suite.expect(mixer.apps == [other, call] && mixer.refreshCount == 0 && mixer.applied.isEmpty
                     && preferences.arrays[key]?.count == 3, "stale controls cannot opt a call into mixing")

        mixer.setCallAppVolumeControl(true, for: call)
        let active = mixer.apps[1]
        suite.expect(active.volumeControlID != nil && active.pendingVolume == nil && active.mutedRequest == nil
                     && active.defaultChange == nil && !active.awaitingOutput && active.universalOutputRouteUID == nil,
                     "a new call editor starts without pending actions from the previous output")
        suite.expect(!active.isBypassed && active.volume == 0.6 && active.selectedOutputDeviceUID == "offline"
                     && active.outputDeviceUnavailable && active.effectiveOutputDeviceUID == "speakers",
                     "an offline saved output stays selected while the call follows the default")
        suite.expect(preferences.arrays[key] == ["com.hnc.discord", "com.microsoft.teams2"],
                     "call opt-ins use sorted, unique bundle IDs even for process rows")

        mixer.setCallAppVolumeControl(false, for: active)
        let protected = mixer.apps[1]
        suite.expect(protected.volumeControlID != active.volumeControlID && protected.isBypassed
                     && !protected.outputDeviceUnavailable && protected.effectiveOutputDeviceUID == nil
                     && protected.selectedOutputDeviceUID == nil && protected.volume == 1,
                     "disabling control retires the editor and clears even an unavailable route")
        suite.expect(mixer.apps[0] == other && mixer.applied == [active, protected] && mixer.refreshCount == 2
                     && preferences.arrays[key] == ["com.microsoft.teams2"],
                     "only the selected call is rerouted once per accepted change")
    }
}
