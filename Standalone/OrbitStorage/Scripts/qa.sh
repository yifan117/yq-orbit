#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache" CLANG_MODULE_CACHE_PATH="$PWD/.build/clang" MACOSX_DEPLOYMENT_TARGET=14.0

swift run --disable-sandbox --cache-path .build/cache -j 2 StorageChecks
bash Scripts/build.sh
app="build/Orbit Storage.app"
binary="$app/Contents/MacOS/OrbitStorage"
test "$(lipo -archs "$binary")" = arm64
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = com.yqsoftware.OrbitStorage
test "$(plutil -extract LSMinimumSystemVersion raw "$app/Contents/Info.plist")" = 14.0
otool -l "$binary" | grep 'minos 14.0'
cmp LICENSE "$app/Contents/Resources/LICENSE.txt"
codesign -dv --verbose=2 "$app" 2>&1 | grep 'Signature=adhoc'
shasum -a 256 "$binary"

work="$(mktemp -d "${TMPDIR:-/tmp}/orbit-storage-smoke.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/home" "$work/tmp"
# Compile first so an extracted bundle does not wait for the compiler in a synced folder.
swiftc -swift-version 6 -parse-as-library -O -target arm64-apple-macosx14.0 \
    -module-cache-path "$SWIFTPM_MODULECACHE_OVERRIDE" -I .build/release/Modules \
    Sources/OrbitStorage/Explorer.swift Tests/Smoke.swift .build/release/StorageCore.build/*.swift.o \
    -o "$work/OrbitStorage"
copy="$work/Orbit Storage.app"
ditto -x -k build/Storage-local.zip "$work"
cmp "$binary" "$copy/Contents/MacOS/OrbitStorage"
codesign --verify --strict --deep "$copy"
# Run the explorer model and release core with a headless entry point in the test copy.
cp -X "$work/OrbitStorage" "$copy/Contents/MacOS/OrbitStorage"
codesign --force --sign - --timestamp=none "$copy"
codesign --verify --strict --deep "$copy"
HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work/tmp" "$copy/Contents/MacOS/OrbitStorage"
codesign --verify --deep "$app"
