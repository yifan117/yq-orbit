#!/bin/bash
set -euo pipefail
image="${1:?Pass the disk image}"
expected="${2:?Pass the verified Orbit.app}"
: "${ORBIT_TEAM_ID:?Set the Apple Developer team}"
[[ "$ORBIT_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]
codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$ORBIT_TEAM_ID\"" "$image"
xcrun stapler validate "$image"
spctl --assess --type open --context context:primary-signature --verbose=2 "$image"
hdiutil verify "$image"
base=$(mktemp -d /private/tmp/orbit-dmg-verify.XXXXXXXX)
mount="$base/volume"
mkdir "$mount"
cleanup() { hdiutil detach "$mount" >/dev/null 2>&1 || true; rmdir "$mount" "$base" 2>/dev/null || true; }
trap cleanup EXIT
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" "$image" >/dev/null
[[ -L "$mount/Applications" && "$(readlink "$mount/Applications")" == /Applications ]]
[[ -s "$mount/.DS_Store" ]]
codesign --verify --deep --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$ORBIT_TEAM_ID\" and identifier \"com.yifan117.Orbit\"" "$mount/Orbit.app"
xcrun stapler validate "$mount/Orbit.app"
spctl --assess --type execute --verbose=2 "$mount/Orbit.app"
source_hash=$(codesign -dvvv "$expected" 2>&1 | awk -F= '/^CDHash=/{print $2}')
image_hash=$(codesign -dvvv "$mount/Orbit.app" 2>&1 | awk -F= '/^CDHash=/{print $2}')
[[ -n "$source_hash" && "$source_hash" == "$image_hash" ]] || { echo 'DMG contains a different app.' >&2; exit 1; }
echo 'Disk image and Applications shortcut verified; app matches the signed ZIP.'
