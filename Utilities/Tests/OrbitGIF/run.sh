#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
src=Sources/RecorderGIFCodec
xcrun clang -std=c99 -O2 -Wall -Wextra -I"$src" Tests/OrbitGIF/Frames.c \
    "$src/RecorderGIFCodec.c" "$src/vendor/cgif/cgif_raw.c" -o "$work/check"
"$work/check"
