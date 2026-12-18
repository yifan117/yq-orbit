#!/bin/bash
# Prepare all release assets locally. Publication remains a separate action.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${ORBIT_RELEASE_TAG:?Set the public release tag}"
: "${ORBIT_TEAM_ID:?Set the Apple Developer team}"
: "${SIGN_IDENTITY:?Set the Developer ID signing identity}"
bash Scripts/build.sh
bash Scripts/notarize.sh
bash Scripts/package-dmg.sh
bash Scripts/prepare-update.sh
echo "Prepared Orbit.dmg, orbit-mac.zip, orbit-update.zip and signed orbit.xml. Upload all four to a draft release before publishing."
