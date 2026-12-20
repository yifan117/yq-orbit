#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# YQ modification 2026-12-20: Exercise app-only cursor and indicator contracts offline.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
sources="$here/../../Sources/YQUtilities"
recorder="$sources/Services/Recorder"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/orbit-effects.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch/"
swiftc -j 1 -module-cache-path "${SWIFT_MODULECACHE_PATH:-$scratch/modules}" \
    -target arm64-apple-macosx14.0 "$sources/UI/OverlayPanel.swift" \
    "$recorder"/Recorder{Indicator,Motion,PointerTrack,CursorCatalog}.swift \
    "$here/main.swift" -o "$scratch/check"
"$scratch/check"
