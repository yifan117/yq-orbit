#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 YQ Software Solutions
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/orbit-commands.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch"
src=Sources/YQUtilities/Services
# Keep macOS input and workspace APIs out of the executable. Only the fixtures
# define those names. Compile the production bodies without their imports.
{
    printf 'import Foundation\nimport Combine\n'
    for file in CommandBar/CommandBar{Selection,ScriptRunner} ManagedDownloads/WhatsAppDownloadScheduler; do
        sed '/^import /d' "$src/$file.swift"
    done
} > "$scratch/Services.swift"
swiftc -j 1 -target arm64-apple-macosx14.0 -module-cache-path "$scratch/modules" \
    Tests/OrbitCommands/main.swift "$scratch/Services.swift" -o "$scratch/run"
"$scratch/run"
