#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=${ORBIT_OUTPUT_DIR:-.build}
mkdir -p "$output"
rpath=(-Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
if [[ "${ORBIT_PRIVATE_BETA:-0}" == 1 ]]; then
  if [[ "${SIGN_IDENTITY:--}" != "-" ]]; then
    echo "Private betas must use local ad hoc signing." >&2
    exit 1
  fi
  channel=private-beta
  swift build --disable-automatic-resolution -c release "${rpath[@]}" -Xswiftc -DORBIT_PRIVATE_BETA
else
  channel=customer
  swift build --disable-automatic-resolution -c release "${rpath[@]}"
fi
bin=$(swift build -c release --show-bin-path)
staging=$(mktemp -d .build/orbit-stage.XXXXXXXX)
trap 'rm -rf "$staging"' EXIT
app="$staging/Orbit.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/Orbit" "$app/Contents/MacOS/Orbit"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
plutil -insert OrbitBuildChannel -string "$channel" "$app/Contents/Info.plist"
install -m 644 LICENSE "$app/Contents/Resources/Orbit-LICENSE.txt"
install -m 644 Resources/Orbit.icns "$app/Contents/Resources/Orbit.icns"
ditto "$bin/Lottie_Lottie.bundle" "$app/Contents/Resources/Lottie_Lottie.bundle"
ditto Resources/Licenses "$app/Contents/Resources/Licenses"
for lib in SwiftTerm lottie-ios; do
  install -m 644 ".build/checkouts/$lib/LICENSE" "$app/Contents/Resources/$lib-LICENSE.txt"
done
mkdir -p "$app/Contents/Frameworks"
fw="$app/Contents/Frameworks/Sparkle.framework"
ditto "$bin/Sparkle.framework" "$fw"
install -m 644 .build/artifacts/sparkle/Sparkle/LICENSE "$app/Contents/Resources/Sparkle-LICENSE.txt"
signing=(--force --options runtime --sign "${SIGN_IDENTITY:--}")
if [[ "${SIGN_IDENTITY:--}" != "-" ]]; then
  signing+=(--timestamp)
fi
# Sign nested services first. Only Orbit receives the app entitlements.
for helper in "$fw"/Versions/B/XPCServices/*.xpc "$fw/Versions/B/Autoupdate" "$fw/Versions/B/Updater.app" "$fw"; do
  codesign "${signing[@]}" "$helper"
done
codesign "${signing[@]}" --entitlements Resources/Orbit.entitlements "$app"
codesign --verify --deep --strict --verbose "$app"
if [[ -e "$output/Orbit.app" ]]; then
  mv "$output/Orbit.app" "$staging/previous.app"
fi
if ! mv "$app" "$output/Orbit.app"; then
  if [[ -e "$staging/previous.app" ]]; then
    mv "$staging/previous.app" "$output/Orbit.app"
  fi
  exit 1
fi
