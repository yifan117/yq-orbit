#!/bin/bash
# Run after Developer ID signing, notarization and stapling. Never uploads a build.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${ORBIT_OUTPUT_DIR:-.build}
app="$output/Orbit.app"
plist="$app/Contents/Info.plist"
if [[ $(plutil -extract OrbitBuildChannel raw -o - "$plist") != customer ]]; then
  echo "Only a customer build can be packaged for sale." >&2
  exit 1
fi
if [[ ! "${ORBIT_TEAM_ID:-}" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "Set ORBIT_TEAM_ID to your Apple Developer team identifier." >&2
  exit 1
fi
verify_app() {
  local item="$1" signing
  codesign --verify --deep --strict --verbose=2 "$item"
  signing=$(codesign -dvv "$item" 2>&1)
  grep -Fxq 'Identifier=com.yifan117.Orbit' <<<"$signing"
  grep -Fxq "TeamIdentifier=$ORBIT_TEAM_ID" <<<"$signing"
  grep -q '^Timestamp=' <<<"$signing"
  grep -q '^Authority=Developer ID Application:' <<<"$signing"
  grep -q 'flags=.*runtime' <<<"$signing"
  xcrun stapler validate "$item"
  spctl --assess --type execute --verbose "$item"
}
verify_app "$app"
stage=$(mktemp -d .build/customer.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
ditto -c -k --keepParent "$app" "$stage/orbit-mac.zip"
ditto -x -k "$stage/orbit-mac.zip" "$stage/verify"
verify_app "$stage/verify/Orbit.app"
mv "$stage/orbit-mac.zip" "$output/orbit-mac.zip"
shasum -a 256 "$output/orbit-mac.zip"
