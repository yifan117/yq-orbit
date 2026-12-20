#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-notices.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/" HOME="$scratch" CFFIXED_USER_HOME="$scratch"
python3 -B Tests/OrbitNotices/extract.py > "$scratch/main.swift"
notch=Sources/YQUtilities/Services/Notch
swiftc -j 1 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$scratch/cache}" \
    "$notch"/Notch{NotificationReaderCore,MusicAutomationSupport,PlaybackCommand,PlaybackSource}.swift \
    Tests/{NotchNotificationReaderTests,OrbitNoticesRegressionTests}.swift \
    "$scratch/main.swift" -o "$scratch/check"
"$scratch/check" "$scratch"
