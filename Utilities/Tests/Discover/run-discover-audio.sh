#!/bin/bash
# Run from the Mac repo root with the private contract or integrated value type as $1.
set -euo pipefail
work=$(mktemp -d "${TMPDIR:-/tmp}/orbit-discover-audio.XXXXXX")
trap 'rm -rf "$work"' EXIT
# Retain the original volume selection, device construction and model. Only the
# low-level hardware accessors are supplied by the isolated test fixture.
awk '
  /^import SwiftUI$/ { print "import Combine"; next }
  /^  static func read<T>/ { skip = 1 }
  /^  static func volumeAddresses\(/ { skip = 0 }
  /^struct OrbitAudioView:/ { exit }
  !skip { print }
' Sources/Orbit/AudioWorkspace.swift > "$work/Model.swift"
swiftc -target arm64-apple-macosx14.0 -module-cache-path "${AUDIO_TEST_CACHE:-$work/cache}" "${1:?Pass the DiscoverBuiltIn declaration file}" \
    Utilities/Sources/YQUtilities/Discover/DiscoverAudio.swift \
    "$work/Model.swift" Utilities/Tests/Discover/DiscoverAudioTests.swift -o "$work/audio-tests"
"$work/audio-tests"
