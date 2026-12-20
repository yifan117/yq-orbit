#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
# Added by YQ Software Solutions on 2026-12-20.
set -eu
cd "$(dirname "$0")"
audio=../../Sources/YQUtilities/Services/Audio
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-music.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
TMPDIR="$scratch" swiftc -j 1 -module-cache-path "$scratch/cache" \
    "$audio"/{AudioPriorityService,SoundOutputSwitcher,MixerRoutingSupport}.swift \
    main.swift -o "$scratch/check"
"$scratch/check"
