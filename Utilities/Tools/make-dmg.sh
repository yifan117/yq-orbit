#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Vorssaint

# Modified by YQ Software Solutions on 20 December 2026.
# Use the same signed, headless Finder layout as the other Orbit apps.
set -euo pipefail
cd "$(dirname "$0")/.."
app="build/stage/Orbit Utilities.app"
version=$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")
[[ "$version" =~ ^[a-zA-Z0-9._-]+$ ]] || exit 1
image="dist/YQUtilities-$version.dmg"
bash ../Scripts/make-signed-dmg.sh "$app" "$image"
echo "Signed disk image ready at $image"
