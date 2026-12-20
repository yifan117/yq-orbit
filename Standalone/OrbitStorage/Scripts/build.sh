#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache" CLANG_MODULE_CACHE_PATH="$PWD/.build/clang" MACOSX_DEPLOYMENT_TARGET=14.0

mkdir -p build/Storage.iconset
swift build --disable-sandbox --cache-path .build/cache -j 2 -c release --product OrbitStorage
swift -module-cache-path "$SWIFTPM_MODULECACHE_OVERRIDE" Scripts/Icon.swift build/Storage.iconset

work="$(mktemp -d "${TMPDIR:-/tmp}/orbit-storage.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
app="$work/Orbit Storage.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp -X Resources/Info.plist "$contents/"
cp -X build/Storage.icns "$contents/Resources/"
cp -X LICENSE "$contents/Resources/LICENSE.txt"
cp -X .build/release/OrbitStorage "$contents/MacOS/"
plutil -lint "$contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --deep --verbose=2 "$app"
# Stage outside any cloud-synced checkout so Finder metadata cannot spoil signing.
rm -rf -- "build/Orbit Storage.app"
cp -RX "$app" "build/Orbit Storage.app"
codesign --verify --deep "build/Orbit Storage.app"
# Preserve a pristine local test copy even if a file provider adds FinderInfo later.
ditto -c -k --norsrc --noextattr --keepParent "$app" "$work/Storage-local.zip"
cp -X "$work/Storage-local.zip" build/Storage-local.zip
