# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
"""Compile the actual sound routines with in-memory services and clocks."""
from pathlib import Path
import runpy
import sys

scratch = Path(sys.argv[1])
declaration = runpy.run_path("Tests/generate_sources.py")["declaration"]
services = "Sources/YQUtilities/Services/"
audio = services + "Audio/"
airplay = audio + "AirPlayRouteManager.swift"
music = audio + "MusicLaunchBlocker.swift"
roller = audio + "PreciseVolumeRollerService.swift"

# Reuse the input contract's simulated HAL and preferences without running the
# whole input suite. Use the same substitutions as generate_sources.py.
contract = Path("Tests/MixerInputVolumeTests.swift").read_text()
fixture, marker, _ = contract.partition("    static func run(_ suite: TestSuite)")
assert marker
source = audio + "AudioInputDeviceManager.swift"
inputs = (declaration(source, "struct MixerInputDevice:")
          + declaration(source, "final class AudioInputDeviceManager:")
          + declaration(services + "QuickTools/MicMuteService.swift", "final class MicMuteService:"))
inputs = (inputs.replace("fileprivate ", "").replace("private(set) ", "").replace("private ", "")
          .replace("static let shared =", "static var shared ="))
for operation in ("HasProperty", "IsPropertySettable", "GetPropertyDataSize", "GetPropertyData",
                  "SetPropertyData", "AddPropertyListener", "RemovePropertyListener"):
    inputs = inputs.replace("AudioObject" + operation + "(", "HAL." + operation + "(")
reaction = declaration(services + "Notch/NotchMascotSupport.swift", "enum NotchMascotReaction:")
(scratch / "Input.swift").write_text(fixture + inputs + "}\n" + reaction)
(scratch / "Mix.swift").write_text("import Foundation\n" + "".join(
    declaration(airplay, prefix) for prefix in ("final class AudioRingBuffer:", "final class LinearResampler:",
                                               "final class MixingAudioSource:", "struct AirPlayRendererWatch ")))
(scratch / "main.swift").write_text(Path("Tests/OrbitSound/main.swift.in").read_text())


def inject(name, source, groups):
    text = Path("Tests/OrbitSound/" + name + ".swift.in").read_text()
    for marker, prefixes in groups.items():
        token = "// " + marker
        assert text.count(token) == 1
        body = "".join(declaration(source, "    " + prefix).replace("private ", "", 1)
                       for prefix in prefixes)
        text = text.replace(token, body)
    (scratch / (name + ".swift")).write_text(text)


inject("AirPlay", airplay, {
    "FEED": ["private func provide(", "private func checkRendererHealth("],
    "PICKER": ["func routePickerViewDidEndPresentingRoutes(", "private func refreshAfterRouteSelection("]
})
(scratch / "Suite.swift").write_text("import Foundation\n" + declaration("Tests/TestSuite.swift", "final class TestSuite "))
inject("Playback", music, {
    "OPEN": ["private func openReplacementIfConfigured(", "private static func replacementApplicationURL("],
    "SEND": ["private static func send(", "private static func playbackFailure("]
})
inject("Volume", roller, {
    "VOLUME": ["private func start(", "private func makeVolumeTap(", "private func applyMonitorVolumeKey(",
               "private func playFeedbackIfReady("]
})
volume = scratch / "Volume.swift"
level = declaration(services + "Display/MonitorVolumeKeySettings.swift", "    func requestedLevel(")
volume.write_text(volume.read_text().replace("// LEVEL", level))
