# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
"""Compile production declarations with only the platform boundaries simulated."""
from pathlib import Path
import sys

sys.path.insert(0, "Tests")
from generate_sources import declaration

scratch = Path(sys.argv[1])
services = "Sources/YQUtilities/Services/"
audio = services + "Audio/"
mixer = audio + "AppVolumeMixer.swift"
air = audio + "AirPlayRouteManager.swift"
mic = services + "QuickTools/MicMuteService.swift"
panel = "Sources/YQUtilities/UI/MenuPanel/MixerSection.swift"


def members(path, *names, scope=None):
    return "".join(declaration(path, "    " + name, scope=scope).replace("fileprivate ", "", 1)
                   .replace("private ", "", 1) for name in names)


watch = declaration(mixer, "final class LevelCompensationWatch {").replace("private ", "")
for operation in ("AddPropertyListener", "RemovePropertyListener"):
    watch = watch.replace("AudioObject" + operation + "(", "HAL." + operation + "(")
(scratch / "Support.swift").write_text(
    "import CoreAudio\nimport Foundation\n" + declaration("Tests/TestSuite.swift", "final class TestSuite ")
    + "extension MixerLevelCompensationContract {\n" + watch + "}\n"
    + "extension SoundOutputSwitchContract {\nfinal class Mixer {\n"
    + "var outputDevices: [Device] = []\nvar currentOutputDeviceUID: String?\nvar switchedTo: [String] = []\n"
    + "func setUniversalOutputDeviceUID(_ uid: String) -> Bool { switchedTo.append(uid); return true }\n"
    + members(mixer, "func switchToNextSoundOutput(") + "}\n}\n")

fixture = Path("Tests/OrbitVolumes/Fixture.swift.in").read_text()
for key, body in {
    "MIXER": members(mixer, "enum OutputKeyResult:", "private struct OutputStep {",
                     "private func applyQueuedOutputSteps(", "private func republishSystemOutput(",
                     "private func chooseAirPlaySpeaker("),
    "PANEL": members(panel, "private func moveAction("),
    "BUFFER": members(air, "private func makeSampleBuffer(", "private func renderStereoBlock("),
    "PICKER": members(air, "func presentPicker(", "private func pickerAnchor("),
    "INPUT": members(audio + "AudioInputDeviceManager.swift", "private func restoreOriginalInputDevice(",
                     "private func takeInputOverride("),
    "WARNING": members(mic, "private func refreshManualWarning("),
    "DEVICES": members(mic, "private static func audioDeviceIDs(")
               + members(mixer, "fileprivate static func outputStreamChannels(",
                         "private static func muteElements(", "private static func outputMuted("),
    "TAP": members(mixer, "func stop() {", "private struct TapResources {", scope="private final class TapGainEngine:"),
    "CONFIG": members(mixer, "func stop() {", scope="private final class MixerTapConfiguration {")
              .replace("AudioObjectRemovePropertyListener(", "Self.AudioObjectRemovePropertyListener("),
    "MEDIA": members(audio + "MusicLaunchBlocker.swift", "private func installMediaKeyTap(",
                     "private func makeMediaKeyObservation(")
}.items():
    marker = "// " + key + "\n"
    assert fixture.count(marker) == 1, marker
    fixture = fixture.replace(marker, body)
(scratch / "main.swift").write_text(fixture)
