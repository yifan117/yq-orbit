#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=${ORBIT_OUTPUT_DIR:-.build}
app=${ORBIT_APP_PATH:-$output/Orbit.app}
image="$output/Orbit.dmg"
profile=${ORBIT_NOTARY_PROFILE:-Orbit}
: "${ORBIT_TEAM_ID:?Set the Apple Developer team}"
: "${SIGN_IDENTITY:?Set a Developer ID signing identity}"
[[ "$ORBIT_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]
codesign --verify --deep --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$ORBIT_TEAM_ID\" and identifier \"com.yifan117.Orbit\"" "$app"
xcrun stapler validate "$app"
mkdir -p "$output"
if [[ ! -e "$image" ]]; then
  if [[ ! -x .build/dmg-tools/bin/python ]]; then
    python3 -m venv .build/dmg-tools
    .build/dmg-tools/bin/pip install -r Scripts/dmg-requirements.txt
  fi
  .build/dmg-tools/bin/python Scripts/create-dmg.py --app "$app" --output "$image"
  codesign --force --timestamp --identifier com.yifan117.Orbit.Installer --sign "$SIGN_IDENTITY" "$image"
fi
codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$ORBIT_TEAM_ID\"" "$image"
if ! xcrun stapler validate "$image" >/dev/null 2>&1; then
  cdhash=$(codesign -dvvv "$image" 2>&1 | awk -F= '/^CDHash=/{print $2}')
  [[ "$cdhash" =~ ^[a-f0-9]{40}$ ]]
  work=".build/dmg-notary/$cdhash"
  mkdir -p "$work"
  if [[ ! -s "$work/submitted.json" ]]; then
    xcrun notarytool submit "$image" --keychain-profile "$profile" --output-format json > "$work/submitted.json"
  fi
  id=$(plutil -extract id raw -o - "$work/submitted.json")
  xcrun notarytool wait "$id" --keychain-profile "$profile" --timeout 30m
  xcrun notarytool info "$id" --keychain-profile "$profile" --output-format json > "$work/status.json"
  [[ $(plutil -extract status raw -o - "$work/status.json") == Accepted ]]
  xcrun stapler staple "$image"
fi
bash Scripts/verify-dmg.sh "$image" "$app"
shasum -a 256 "$image"
