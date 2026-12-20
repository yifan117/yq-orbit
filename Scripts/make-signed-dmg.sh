#!/bin/bash
# Build a local signed image. Release notarisation is a separate step.
set -euo pipefail
app="${1:?Pass an Orbit application bundle}"
image="${2:?Pass the destination disk image path}"
scripts=$(cd "$(dirname "$0")" && pwd)
tools="$scripts/../.build/dmg-tools"
python3 "$scripts/dmg_signing.py" "$app"
if [[ ! -x "$tools/bin/python" ]] || ! "$tools/bin/python" -c 'import dmgbuild' 2>/dev/null; then
  python3 -m venv "$tools"
  "$tools/bin/pip" install -r "$scripts/dmg-requirements.txt"
fi
"$tools/bin/python" "$scripts/create-dmg.py" --app "$app" --output "$image"
python3 "$scripts/dmg_signing.py" "$app" --image "$image"
