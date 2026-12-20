#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=${ORBIT_OUTPUT_DIR:-.build}
app=${ORBIT_APP_PATH:-$output/Orbit.app}
image="$output/Orbit.dmg"
profile=${ORBIT_NOTARY_PROFILE:-Orbit}
: "${ORBIT_TEAM_ID:?Set the Apple Developer team}"
: "${SIGN_IDENTITY:?Set a Developer ID signing identity}"
[[ "${app##*/}" == Orbit.app && ! -L "$image" ]] || exit 1
python3 Scripts/dmg_signing.py "$app"
xcrun stapler validate "$app"
if [[ ! -e "$image" ]]; then
  bash Scripts/make-signed-dmg.sh "$app" "$image"
fi
# Cached and resumed builds must satisfy the same distribution requirements.
python3 Scripts/dmg_signing.py "$app" --image "$image"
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
