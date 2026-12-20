#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc Sources/YQUtilities/OrbitCore/*.swift Tests/OrbitCore/Behaviour.swift -o "$scratch/checks"
"$scratch/checks"
swiftc Sources/YQUtilities/OrbitCore/Clipboard*.swift \
    Sources/YQUtilities/Services/GeneralPasteboardAccess.swift \
    Sources/YQUtilities/Services/Clipboard/ClipboardAutoClearService.swift \
    Tests/OrbitCore/CleanupService.swift -o "$scratch/cleanup"
"$scratch/cleanup"
