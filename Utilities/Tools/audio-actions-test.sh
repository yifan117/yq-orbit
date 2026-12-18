#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
audio=Sources/YQUtilities/Services/Audio
swiftc -parse-as-library -target arm64-apple-macosx14.0 "$audio/OrbitAudioAutomation.swift" \
    "$audio/OrbitAudioEffects.swift" "$audio/OrbitAudioControlTypes.swift" \
    Tests/AudioActions/AudioActions{Boundary,Tests}.swift -o "$scratch/actions"
"$scratch/actions"
