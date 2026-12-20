#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -euo pipefail
cd "$(dirname "$0")"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-activities.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
notch=../../Sources/YQUtilities/Services/Notch
# Use the production session and service with a deterministic clock.
# Replace only the preference loader in the model. Keep the service intact.
python3 -B - "$notch/NotchTimerSupport.swift" > "$scratch/Model.swift" <<'PY'
from pathlib import Path
import sys

text = Path(sys.argv[1]).read_text()
model = text[:text.index("enum NotchTimerRulerScale")]
model += text[text.index("struct NotchPomodoroConfiguration:"):text.index("    static func load(")]
model += "    static func load() -> Self { Self() }\n}\n"
model += text[text.index("struct NotchTimerSession:"):text.index("enum NotchTimerSupport {")]
print(model)
PY
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/cache}" \
    "$scratch/Model.swift" "$notch/NotchTimerService.swift" main.swift -o "$scratch/check"
"$scratch/check"
