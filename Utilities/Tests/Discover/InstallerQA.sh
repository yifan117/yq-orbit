#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
cd "$(dirname "$0")/../.."
# Avoid Finder metadata on synchronised project folders invalidating signed fixtures.
scratch="${ORBIT_QA_SCRATCH:-${TMPDIR:-/private/tmp}}/installer-ui"
mkdir -p "$scratch"
root="$(mktemp -d "$scratch/OrbitDiscoverQA.XXXXXXXX")"
trap 'rm -rf -- "$root"' EXIT
mkdir -p "$root"/{Home,Applications,Bin}
export HOME="$root/Home" CFFIXED_USER_HOME="$root/Home" TMPDIR="$root"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/installer-ui/cache"
printf 'int main(void) { return 0; }\n' > "$root/main.c"
xcrun clang -arch arm64 -mmacosx-version-min=14.0 "$root/main.c" -o "$root/Fixture"
for pair in Storage1 Storage2 Markup1 Markup2; do
    name="${pair%?}"
    build="${pair: -1}"
    bundle="$root/$pair.app"
    mkdir -p "$bundle/Contents/MacOS"
    cp -X "$root/Fixture" "$bundle/Contents/MacOS/Fixture"
    cat > "$bundle/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleExecutable</key><string>Fixture</string>
<key>CFBundleIdentifier</key><string>com.yqsoftware.Orbit$name</string>
<key>CFBundleVersion</key><string>$build</string>
<key>CFBundleShortVersionString</key><string>1.$build</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
EOF
    /usr/bin/codesign --force --sign - --timestamp=none "$bundle"
done
swiftc -j 2 -swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path "$PWD/.build/installer-ui/cache" \
    Sources/YQUtilities/DiscoverInstaller/*.swift Tests/Discover/InstallerQA.swift Tests/Discover/InstallerUITests.swift -o "$root/InstallerQA"
if [[ "${1:-}" == --ui || "${1:-}" == --ui-test ]]; then
    panel="$root/InstallerQA.app"
    mkdir -p "$panel/Contents/MacOS"
    mv "$root/InstallerQA" "$panel/Contents/MacOS/InstallerQA"
    cat > "$panel/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleName</key><string>InstallerQA</string>
<key>CFBundleExecutable</key><string>InstallerQA</string>
<key>CFBundleIdentifier</key><string>com.yqsoftware.DiscoverInstallerQA</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
EOF
    /usr/bin/codesign --force --sign - --timestamp=none "$panel"
    "$panel/Contents/MacOS/InstallerQA" "$root" "$1"
else
    "$root/InstallerQA" "$root"
fi
