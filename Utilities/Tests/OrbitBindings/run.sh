#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions on 2026-12-20. Run isolated input and scratchpad checks.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-bindings.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
python3 -B Tests/OrbitBindings/extract.py > "$scratch/main.swift"
swiftc -j 1 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    Sources/YQUtilities/Core/SecureInputSupport.swift \
    Sources/YQUtilities/Services/QuickTools/{ScratchpadSupport,ScratchpadStore}.swift \
    Tests/OrbitBindingsRegressionTests.swift "$scratch/main.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
