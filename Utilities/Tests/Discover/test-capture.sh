#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Run from a Mac checkout with the path to the integration owner's contract.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
contract="${1:?Pass the path to Contract.swift or a standalone DiscoverBuiltIn declaration}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/orbit-capture.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
cp "$contract" "$scratch/Definition.swift"
cd "$here/../../.."

# Compile the host methods verbatim with test-only collaborators. No host startup,
# screen access, user Pictures directory, preferences or system clipboard.
{
  echo 'import AppKit'
  echo 'extension OrbitState {'
  sed -n '/^  func capture() {$/,/^  }$/p' Sources/Orbit/FileTools.swift
  sed -n '/^  nonisolated static func isLocalFile(/,/^  }$/p; /^  func addFiles(/,/^  }$/p' Sources/Orbit/Sessions.swift
  echo '}'
} > "$scratch/Host.swift"

swiftc -module-cache-path "${CAPTURE_TEST_CACHE:-$scratch/modules}" -parse-as-library \
  "$scratch/Definition.swift" "$scratch/Host.swift" \
  Utilities/Sources/YQUtilities/Discover/DiscoverCapture.swift \
  "$here/DiscoverCaptureTests.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
