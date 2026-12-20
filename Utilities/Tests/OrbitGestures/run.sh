#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-$PWD}/orbit-gestures.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export HOME="$scratch" CFFIXED_USER_HOME="$scratch" TMPDIR="$scratch/"
export CLANG_MODULE_CACHE_PATH="${SWIFT_MODULECACHE_PATH:-$scratch/modules}"

python3 -B - "$scratch/Methods.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

mouse = "Sources/YQUtilities/Services/MouseExceptions/"
defaults = "Sources/YQUtilities/Core/Defaults.swift"
Path(sys.argv[1]).write_text(
    "import Foundation\n"
    + declaration("Tests/TestSuite.swift", "final class TestSuite")
    + "enum Defaults {\n"
    + declaration(defaults, "    static func sanitizedBundleIdentifierList(")
    + declaration(defaults, "    private static func distinct<Element>")
    + "}\nenum MouseAppExceptionSupport {\n"
    + declaration(mouse + "MouseAppExceptionSupport.swift", "    static func isExecutablePathIdentity(")
    + "}\nextension Exceptions {\n"
    + declaration(mouse + "MouseAppExceptions.swift", "    func reload()")
    + "}\n")
PY
swiftc -j 1 -swift-version 5 -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    "$scratch/Methods.swift" Tests/OrbitGestures/main.swift -o "$scratch/check"
"$scratch/check"
