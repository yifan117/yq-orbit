#!/bin/bash
# Submit only to Apple. Packaging succeeds only after acceptance, stapling and Gatekeeper.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${ORBIT_OUTPUT_DIR:-.build}
app="$output/Orbit.app"
profile=${ORBIT_NOTARY_PROFILE:-Orbit}
if [[ ! "${ORBIT_TEAM_ID:-}" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "Set ORBIT_TEAM_ID to the signing team identifier." >&2
  exit 1
fi
[[ $(plutil -extract OrbitBuildChannel raw -o - "$app/Contents/Info.plist") == customer ]] || {
  echo "Expected a customer build." >&2
  exit 1
}
codesign --verify --deep --strict --verbose=2 -R="anchor apple generic and certificate leaf[subject.OU] = \"$ORBIT_TEAM_ID\" and identifier \"com.yifan117.Orbit\"" "$app"
signing=$(codesign -dvvv "$app" 2>&1)
grep -q '^Authority=Developer ID Application:' <<<"$signing"
grep -q '^Timestamp=' <<<"$signing"
grep -q 'flags=.*runtime' <<<"$signing"
digest=$(awk -F= '/^CDHash=/{print $2}' <<<"$signing")
[[ "$digest" =~ ^[0-9a-f]{40}$ ]]
work=".build/notary/$digest"
mkdir -p "$work"
if ! xcrun stapler validate "$app" >/dev/null 2>&1; then
  if [[ ! -s "$work/submitted.json" ]]; then
    ditto -c -k --keepParent "$app" "$work/Orbit.zip"
    xcrun notarytool submit "$work/Orbit.zip" --keychain-profile "$profile" --output-format json >"$work/submitting.json"
    plutil -extract id raw -o - "$work/submitting.json" >/dev/null
    mv "$work/submitting.json" "$work/submitted.json"
  fi
  id=$(plutil -extract id raw -o - "$work/submitted.json")
  echo "Waiting for Apple submission $id"
  xcrun notarytool wait "$id" --keychain-profile "$profile" --timeout 30m || {
    echo 'Check the current submission before retrying. Rerunning resumes this ID.' >&2
    xcrun notarytool info "$id" --keychain-profile "$profile" || exit 1
  }
  xcrun notarytool info "$id" --keychain-profile "$profile" --output-format json >"$work/status.json"
  status=$(plutil -extract status raw -o - "$work/status.json")
  if [[ "$status" != Accepted ]]; then
    echo "Apple reported $status. Packaging stopped." >&2
    if [[ "$status" == Invalid || "$status" == Rejected ]]; then
      xcrun notarytool log "$id" --keychain-profile "$profile" "$work/log.json"
    fi
    exit 1
  fi
  current=$(codesign -dvvv "$app" 2>&1 | awk -F= '/^CDHash=/{print $2}')
  [[ "$digest" == "$current" ]] || { echo "Build changed while waiting." >&2; exit 1; }
  xcrun stapler staple "$app"
fi
bash Scripts/package-customer.sh
