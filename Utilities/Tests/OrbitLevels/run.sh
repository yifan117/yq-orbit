#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions on 2026-12-20. Compile mixer declarations against isolated audio fixtures.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-levels.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/cache}"
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration as decl

audio = "Sources/YQUtilities/Services/Audio/"
source = audio + "AppVolumeMixer.swift"
def methods(*names):
    return "".join(decl(source, "    " + name) for name in names)

watch = decl(source, "final class LevelCompensationWatch {").replace("private ", "")
for op in ("AddPropertyListener", "RemovePropertyListener"):
    watch = watch.replace("AudioObject" + op + "(", "HAL." + op + "(")
routing = "Tests/MixerUniversalRoutingTests.swift"
code = ("import Foundation\nimport CoreAudio\nimport AudioToolbox\n"
        + decl("Tests/TestSuite.swift", "final class TestSuite")
        + "extension MixerLevelCompensationContract {\n" + watch + "}\n"
        + "enum MixerUniversalRoutingContract {\n" + decl(source, "struct MixerApp:")
        + decl(routing, "    static func row(") + "}\n"
        + "enum MixerTapConfigurationTests {\n" + decl("Tests/MixerTapConfigurationTests.swift", "    final class Recovery")
        + "}\nextension MixerTapConfigurationTests.Recovery {\n"
        + methods("private func retryInvalidatedEngine(").replace("private func", "func") + "}\n"
        + "extension MixerHeadphonesDisconnectContract.Mixer {\n"
        + methods("private struct LoweredOutput {", "private struct LoweredOutputState {",
                  "private static func loweringOutputVolumeIfHeadphonesDisconnected(",
                  "private static func restoringLoweredOutputVolume(").replace("private ", "") + "}\n")
keys = audio + "PreciseVolumeRollerSupport.swift"
code += decl(keys, "enum PreciseVolumeRollerDirection:") + decl(keys, "enum PreciseVolumeMediaKey:")
code += decl(audio + "MixerRender.swift", "struct MixerTapFormat:")
code += ("enum MixerTapConfiguration {\n"
         + decl(source, "    struct Source {", scope="private final class MixerTapConfiguration {") + "}\n")
mixer = (decl(source, "    private static let outputVolumeSelectors:", closing="]")
         + methods("private func persistVolume(", "private func persistOutputDeviceUID(",
                   "private static func applyingUniversalOutputRoute(", "private static func deviceStreamSource(",
                   "enum OutputKeyResult:", "private struct OutputAdjustment {", "private struct OutputStep {",
                   "func refreshNativeKeyLevelIfUnobserved(", "private func cancelUnobservedNativeKeyRead(",
                   "private func confirmDirectOutputAdjustment(", "private static func outputAdjustmentIsConfirmed(",
                   "private static func streamLayout(", "private enum OutputWriteResult {",
                   "private static func writeOutputControl<", "private static func setOutputVolume(",
                   "private static func muteElements(", "private static func setOutputMuted("))
airplay = decl(source, "    func stop() {", scope="private final class AirPlayGainEngine:")
airplay += methods("private struct PlaybackResources {")
for name in ("AudioObjectHasProperty", "AudioObjectIsPropertySettable", "AudioObjectSetPropertyData",
             "AudioDeviceStop", "AudioObjectRemovePropertyListener", "AudioDeviceDestroyIOProcID",
             "AudioHardwareDestroyAggregateDevice", "AudioHardwareDestroyProcessTap"):
    assert (mixer + airplay).count(name + "(") == 1, name
    mixer = mixer.replace(name + "(", "HAL." + name + "(")
    airplay = airplay.replace(name + "(", "HAL." + name + "(")
fixture = Path("Tests/OrbitLevels/Fixture.swift.in").read_text()
Path(sys.argv[1]).write_text(code + fixture.replace("// MIXER", mixer).replace("// AIRPLAY", airplay))
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    Sources/YQUtilities/Services/Audio/MixerRoutingSupport.swift \
    Tests/MixerLevelCompensationTests.swift Tests/MixerHeadphonesDisconnectTests.swift \
    Tests/OrbitLevelsRegressionTests.swift "$scratch/main.swift" -o "$scratch/levels"
"$scratch/levels"
