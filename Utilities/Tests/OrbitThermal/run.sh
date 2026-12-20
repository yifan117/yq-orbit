#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Modified by YQ Software Solutions, 20 December 2026.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build
scratch=$(mktemp -d "$PWD/build/thermal.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/build/thermal-cache}"
mkdir -p "$CLANG_MODULE_CACHE_PATH"

# FanControlResumeContract stubs authorize(). Exercise that method separately.
python3 -B - "$scratch/main.swift" <<'PY'
from pathlib import Path
import sys
sys.path.insert(0, "Tests")
from generate_sources import declaration

service = "Sources/YQUtilities/Services/FanControl/FanControlService.swift"
source = Path("Tests/OrbitThermal/Authorization.swift").read_text()
source += "\nextension Authorization {\n"
source += declaration(service, "    enum AccessState:")
source += declaration(service, "    func authorize()")
source += "}\nAuthorization.check()\n"
Path(sys.argv[1]).write_text(source)
PY
swiftc -j 1 -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$scratch/main.swift" -o "$scratch/authorization"
"$scratch/authorization"
