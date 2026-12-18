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
install -m 644 TRADEMARKS.md "$app/Contents/Resources/Orbit-TRADEMARKS.md"
install -m 644 Resources/Orbit.icns "$app/Contents/Resources/Orbit.icns"
# The integration companion is opt-in at build time and never starts with Orbit.
if [[ "${ORBIT_WITH_UTILITIES:-0}" == 1 ]]; then
  utility_app="${ORBIT_UTILITIES_APP:-Utilities/build/stage/Orbit Utilities.app}"
  [[ -d "$utility_app" && -s Resources/UtilitiesCatalog.json ]] || {
    echo "Build Orbit Utilities and export its catalog before packaging." >&2
    exit 1
  }
  codesign --verify --deep --strict "$utility_app"
  codesign --verify --strict -R='identifier "com.yqsoftware.utilities"' "$utility_app"
  if [[ "${SIGN_IDENTITY:--}" != "-" ]]; then
    python3 Scripts/verify-utilities-version.py "$app/Contents/Info.plist" "$utility_app/Contents/Info.plist"
    python3 Utilities/Tools/audio_metadata.py verify "$utility_app/Contents/Resources/Metadata.appintents"
    codesign --verify --strict -R='anchor apple generic and certificate leaf[subject.OU] = "3DGB376AF8"' "$utility_app"
  fi
  mkdir -p "$app/Contents/Helpers"
  ditto "$utility_app" "$app/Contents/Helpers/Orbit Utilities.app"
  install -m 644 Resources/UtilitiesCatalog.json "$app/Contents/Resources/UtilitiesCatalog.json"
  install -m 644 Utilities/UPSTREAM.md "$app/Contents/Resources/Orbit-Utilities-UPSTREAM.md"
  install -m 644 Utilities/UPSTREAM-TRADEMARKS.md "$app/Contents/Resources/Orbit-Utilities-UPSTREAM-TRADEMARKS.md"
  install -m 644 Utilities/LICENSE "$app/Contents/Resources/Orbit-Utilities-LICENSE.txt"
fi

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
