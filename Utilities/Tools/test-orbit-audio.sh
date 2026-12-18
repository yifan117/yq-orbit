#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-audio-tests.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
audio=Sources/YQUtilities/Services/Audio
swiftc -O "$audio/OrbitAudioEffects.swift" "$audio/OrbitAudioTapScratch.swift" Tests/OrbitAudio/OrbitAudioEffectsTests.swift -o "$scratch/dsp"
"$scratch/dsp"
swiftc -O "$audio/OrbitAudioEffects.swift" "$audio/OrbitHeadphoneLibrary.swift" \
    Tests/OrbitAudio/OrbitHeadphoneLibraryTests.swift -o "$scratch/headphones"
"$scratch/headphones"
swiftc -O Sources/YQUtilities/Core/OrbitSoftwareVolumeKeys.swift Sources/YQUtilities/Core/OrbitMicrophonePolicy.swift "$audio/OrbitAudioControlTypes.swift" "$audio/OrbitAudioGroups.swift" "$audio/OrbitAudioGroupAirPlay.swift" \
    Tests/OrbitAudio/OrbitAudioControlTests.swift Tests/OrbitAudio/OrbitAudioGroupTests.swift Tests/OrbitAudio/OrbitAudioKeyTests.swift \
    Tests/OrbitAudio/ModelTestRunner.swift -o "$scratch/models"
"$scratch/models"
swiftc -O "$audio/OrbitAudioEffects.swift" "$audio/OrbitAudioEffectsStore.swift" \
    Tests/OrbitAudio/OrbitAudioStoreTests.swift -o "$scratch/store"
"$scratch/store"
swiftc -O "$audio/OrbitAudioUnitHost.swift" "$audio/OrbitAudioUnitWorker.swift" "$audio/OrbitAudioUnitRack.swift" "$audio/OrbitAudioWorkerTrust.swift" \
    "$audio/OrbitAudioEffects.swift" "$audio/OrbitAudioEffectsStore.swift" "$audio/OrbitAudioPreparedPipeline.swift" \
    "$audio/OrbitAudioGroups.swift" "$audio/OrbitAudioGroupAirPlay.swift" "$audio/OrbitAudioControlTypes.swift" "$audio/OrbitSystemAudioProtocol.swift" \
    "$audio/OrbitAudioTapScratch.swift" "$audio/MixerRender.swift" "$audio/BoostLimiter.swift" \
    Tests/OrbitAudioUnit/Boundary.swift Tests/OrbitAudioUnit/OrbitAudioUnitHostTests.swift -o "$scratch/units"
if [[ $# -gt 0 ]]; then
    : "${ORBIT_TEST_SIGN_IDENTITY:?Choose the matching signing identity for the temporary audio test executable}"
    codesign --force --options runtime --timestamp --identifier com.yqsoftware.utilities.audio-tests --sign "$ORBIT_TEST_SIGN_IDENTITY" "$scratch/units"
    python3 - "$1" <<'PY'
import subprocess,sys
from pathlib import Path
root=Path(sys.argv[1]).resolve()/'Contents'
for exe,args in [(root/'MacOS/YQUtilities',['--orbit-global-audio-worker']),
                 (root/'Helpers/Orbit Audio Unit Host.app/Contents/MacOS/OrbitAudioUnitHost',[])]:
    result=subprocess.run([str(exe),*args],input=b'{}\n',capture_output=True,timeout=5)
    assert result.returncode==77, f'{exe.name} accepted an unauthorised parent: {result.returncode}'
print('Worker trust: both entry points rejected an unauthorised parent before reading audio.')
PY
    "$scratch/units" "$1/Contents/Helpers/Orbit Audio Unit Host.app/Contents/MacOS/OrbitAudioUnitHost"
else
    "$scratch/units"
fi
